// Fails the build when the linked @tidecloak/js cannot answer Asgard's resource-delegation challenge.
// Without this, the app builds and runs, and every delegated call silently ends in a 401
// (DelegationProofNotFound). Published @tidecloak/js (0.14.x) lacks the handler. tidecloak-js branch
// main-asgard-merge has it, and its dist/ must be built (`npm run build` in the package).
//
// The wire protocol changed with asgard 12a4591 / tidecloak-js fd6c41f: the challenge error is
// `DelegationProofNotFound` (was `DPoPDelegationProofNotFound`) and the retry header is
// `Resource-Delegation` (was `DPoP-Resource-Delegation`). An older build (e.g. 6b8860b) still contains
// "Resource-Delegation-Key", but never answers the new challenge - so check the new strings, and refuse
// the old header.
import { existsSync, readFileSync, readdirSync, realpathSync, statSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

// The package's "exports" map hides package.json from require.resolve, so locate it directly.
const linked = join(dirname(fileURLToPath(import.meta.url)), "node_modules", "@tidecloak", "js");
if (!existsSync(linked)) {
  console.error("@tidecloak/js is not installed. Run npm install in this folder.");
  process.exit(1);
}
const pkgDir = realpathSync(linked);

const walk = (dir) => readdirSync(dir).flatMap((f) => {
  const p = join(dir, f);
  return statSync(p).isDirectory() ? walk(p) : p.endsWith(".js") ? [p] : [];
});
let files = [];
try { files = walk(join(pkgDir, "dist", "esm")); } catch { /* no dist */ }
const code = files.map((f) => readFileSync(f, "utf8")).join("\n");

const fix =
  `Check out tidecloak-js branch main-asgard-merge (>= fd6c41f), run \`npm run build\` in ` +
  `packages/tidecloak-js, then build again.\n`;

if (!code.includes("Resource-Delegation-Key")) {
  console.error(
    `\n@tidecloak/js at ${pkgDir} cannot answer Asgard's delegation challenge ` +
    `(no "Resource-Delegation-Key" in dist/esm).\n` + fix,
  );
  process.exit(1);
}
// `(?<!DPoP)`: the old error name contains the new one as a substring.
const answersNewChallenge = /(?<!DPoP)DelegationProofNotFound/.test(code);
const sendsOldHeader = code.includes("DPoP-Resource-Delegation") || code.includes("DPoPDelegationProofNotFound");
if (!answersNewChallenge || sendsOldHeader) {
  console.error(
    `\n@tidecloak/js at ${pkgDir} speaks the OLD delegation protocol ` +
    `(sends "DPoP-Resource-Delegation" / expects "DPoPDelegationProofNotFound").\n` +
    `Asgard 12a4591 answers with error="DelegationProofNotFound" and reads "Resource-Delegation", ` +
    `so every delegated call would loop on 401.\n` + fix +
    `If you just pulled fd6c41f, dist/ is stale: rebuild it.\n`,
  );
  process.exit(1);
}
