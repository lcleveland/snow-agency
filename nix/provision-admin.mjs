// paperclip-admin.service: apply migrations, then make sure the declared admin exists and is an
// instance admin, using the server's own code. Runs before the server, so its port is not open yet.
// Usage: node provision-admin.mjs <server dist dir>
// Env: the server's, plus PAPERCLIP_ADMIN_EMAIL, PAPERCLIP_ADMIN_NAME, PAPERCLIP_ADMIN_PASSWORD_FILE and
// PAPERCLIP_ADMIN_PASSWORD_GENERATE=1 (create that file with a random password if it is missing).
// Additive and idempotent: never changes a password, never demotes anyone except local-board via the
// upstream board claim. The password is never printed.
// Imports internal dist modules (pinned with the package); an upgrade can break them.
import { closeSync, mkdirSync, openSync, readFileSync, writeSync } from "node:fs";
import { dirname } from "node:path";
import { randomBytes } from "node:crypto";

const SRV = process.argv[2];
const NM = `${SRV}/../../..`;
const { createDb, authUsers, instanceUserRoles, inspectMigrations, reconcilePendingMigrationHistory, applyPendingMigrations } =
  await import(`${NM}/@paperclipai/db/dist/index.js`);
const { eq } = await import(`${NM}/drizzle-orm/index.js`);
const { loadConfig } = await import(`${SRV}/config.js`);
const { createBetterAuthInstance } = await import(`${SRV}/auth/better-auth.js`);
const { claimFirstInstanceAdmin } = await import(`${SRV}/first-admin-claim.js`);
const { initializeBoardClaimChallenge, getBoardClaimWarningUrl, claimBoardOwnership } = await import(`${SRV}/board-claim.js`);
const { accessService } = await import(`${SRV}/services/access.js`);

const log = (m) => console.log(`paperclip-admin: ${m}`);
const email = process.env.PAPERCLIP_ADMIN_EMAIL.trim().toLowerCase();
const name = process.env.PAPERCLIP_ADMIN_NAME || email;
const pwFile = process.env.PAPERCLIP_ADMIN_PASSWORD_FILE;

function password() {
  if (process.env.PAPERCLIP_ADMIN_PASSWORD_GENERATE === "1") {
    mkdirSync(dirname(pwFile), { recursive: true, mode: 0o700 });
    try {
      const fd = openSync(pwFile, "wx", 0o600); // O_CREAT|O_EXCL: never overwrite an existing password
      writeSync(fd, randomBytes(24).toString("base64url") + "\n");
      closeSync(fd);
      log(`generated the admin password into ${pwFile}`);
    } catch (e) {
      if (e.code !== "EEXIST") throw e;
    }
  }
  return readFileSync(pwFile, "utf8").replace(/\r?\n$/, "");
}

const config = { ...loadConfig(), authDisableSignUp: false }; // own instance only; the server's flag is untouched
const dbUrl = config.databaseUrl ?? process.env.DATABASE_URL;

// Same order as the server's ensureMigrations with auto-apply.
const migrationUrl = config.databaseMigrationUrl ?? dbUrl;
let state = await inspectMigrations(migrationUrl);
if (state.status === "needsMigrations" && state.reason === "pending-migrations") {
  await reconcilePendingMigrationHistory(migrationUrl);
  state = await inspectMigrations(migrationUrl);
}
if (state.status !== "upToDate") {
  log(`applying ${state.pendingMigrations?.length ?? "pending"} migrations`);
  await applyPendingMigrations(migrationUrl);
}

const db = createDb(dbUrl);
try {
  const findUser = async () => (await db.select().from(authUsers).where(eq(authUsers.email, email)))[0];
  let user = await findUser();
  if (!user) {
    const auth = createBetterAuthInstance(db, config, []);
    await auth.api.signUpEmail({ body: { email, password: password(), name } });
    user = await findUser();
    log(`created user ${email} (${user.id})`);
  }

  const admins = (await db.select().from(instanceUserRoles).where(eq(instanceUserRoles.role, "instance_admin"))).map((r) => r.userId);
  if (admins.includes(user.id)) {
    log(`${email} is already an instance admin`);
  } else if (admins.length === 0) {
    const r = await claimFirstInstanceAdmin(db, { userId: user.id });
    if (r.status !== "claimed") throw new Error(`first-admin claim: ${r.status}`);
    log(`${email} claimed the first instance admin`);
  } else if (admins.length === 1 && admins[0] === "local-board") {
    // Former local_trusted instance: the supported migration (local-board loses admin, user owns every company).
    await initializeBoardClaimChallenge(db, { deploymentMode: "authenticated" });
    const u = new URL(getBoardClaimWarningUrl("127.0.0.1", 0));
    const r = await claimBoardOwnership(db, { token: u.pathname.split("/").pop(), code: u.searchParams.get("code"), userId: user.id });
    if (r.status !== "claimed") throw new Error(`board claim: ${r.status}`);
    log(`${email} claimed the board from local-board (local-board is no longer an instance admin)`);
  } else {
    await accessService(db).promoteInstanceAdmin(user.id);
    log(`${email} promoted to instance admin (existing admins kept)`);
  }
} finally {
  await db.$client?.end?.({ timeout: 5 });
}
