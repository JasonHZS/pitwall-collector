#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pitwall-opencode-tui.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
PITWALL_HOME="$tmp/pitwall" TERM_PROGRAM=otty TMUX= PW_OPENCODE_TUI="$root/opencode/pitwall/tui.ts" node --no-warnings --input-type=module -e '
import { pathToFileURL } from "node:url";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const home = process.env.PITWALL_HOME;
const clientFile = join(home, "opencode", "clients", `${process.pid}.json`);
const focusDir = join(home, "opencode", "focus");
const focusFile = join(focusDir, String(process.pid));
const pinDir = join(home, "opencode", "pin");
const pinFile = join(pinDir, String(process.pid));
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const checks = [];
const check = (name, ok) => checks.push([name, !!ok]);
const read = () => existsSync(clientFile) ? JSON.parse(readFileSync(clientFile, "utf8")) : undefined;

// A fake TUI: one root with a subagent child, tabs on, and calls recorded.
let route = { type: "session", sessionID: "ses_child" };
let tabsOn = true;
const tabs = [{ sessionID: "ses_root", active: true }, { sessionID: "ses_other", active: false }];
const calls = [];
const ctx = {
  location: { directory: "/repo" },
  data: { session: { root: (id) => id === "ses_child" ? "ses_root" : id } },
  ui: {
    router: {
      current: () => route,
      navigate: (destination) => { calls.push(["navigate", destination.sessionID]); route = destination; },
    },
    tabs: {
      enabled: () => tabsOn,
      list: () => tabs,
      focus: (id) => { calls.push(["focus", id]); route = { type: "session", sessionID: id }; return true; },
    },
  },
};
// A request left behind by an earlier process with this pid.
mkdirSync(focusDir, { recursive: true });
writeFileSync(focusFile, "ses_other");
mkdirSync(pinDir, { recursive: true });
writeFileSync(pinFile, "old-process");
const mod = await import(pathToFileURL(process.env.PW_OPENCODE_TUI).href);
const cleanup = await mod.default.setup(ctx);
check("a request left for an earlier process with this pid is dropped at startup",
  !existsSync(focusFile) && !existsSync(pinFile) && calls.length === 0);
let client = read();
check("client file names this process, its terminal and start time",
  client?.pid === process.pid && client.terminal === "otty" && client.cwd === "/repo" &&
  Math.abs(client.started - (Date.now() - process.uptime() * 1000)) < 2000);
check("a subagent view and tabs are reported as root sessions",
  client?.current === "ses_root" && client.tabs.join("|") === "ses_root|ses_other");

mkdirSync(focusDir, { recursive: true });
writeFileSync(focusFile, "ses_other");
await sleep(700);
client = read();
check("a focus request switches tabs, is consumed and the new session is published",
  calls.some(([kind, id]) => kind === "focus" && id === "ses_other") && !existsSync(focusFile) && client?.current === "ses_other");

tabsOn = false;
writeFileSync(focusFile, "ses_root");
await sleep(700);
check("without tabs the client navigates to the session",
  calls.some(([kind, id]) => kind === "navigate" && id === "ses_root") && read()?.current === "ses_root" && read()?.tabs.length === 0);

const before = calls.length;
writeFileSync(focusFile, "../escape");
await sleep(700);
check("an unsafe session id is dropped without navigating", calls.length === before && !existsSync(focusFile));

route = { type: "session", sessionID: "ses_child" };
writeFileSync(pinFile, "first-pin-request");
await sleep(700);
client = read();
check("a pin request acknowledges the fresh root route without navigating",
  client?.supportsPin === true && client.pinRequest === "first-pin-request" && client.current === "ses_root" &&
  calls.length === before && !existsSync(pinFile));

route = { type: "session", sessionID: "ses_other" };
await sleep(700);
check("a route change invalidates the previous pin acknowledgement",
  read()?.current === "ses_other" && read()?.pinRequest === undefined);

writeFileSync(focusFile, "ses_root");
writeFileSync(pinFile, "pin-during-focus");
await sleep(850);
check("a pin concurrent with focus is cancelled and never acknowledges the new route",
  read()?.current === "ses_root" && read()?.cancelledPinRequest === "pin-during-focus" &&
  read()?.pinRequest === undefined && !existsSync(pinFile));

writeFileSync(pinFile, "retry-after-focus");
await sleep(700);
check("a new pin request after focus completes acknowledges the new route",
  read()?.current === "ses_root" && read()?.pinRequest === "retry-after-focus" && read()?.cancelledPinRequest === undefined);

route = { type: "home" };
writeFileSync(pinFile, "pin-from-home");
await sleep(700);
check("the home screen acknowledges the request with no current session",
  read()?.current === null && read()?.pinRequest === "pin-from-home");

const sendFocus = (token, opts = {}) => writeFileSync(focusFile, JSON.stringify({
  v: 1, sessionID: "ses_other", token, started: client.started, expiresAt: Date.now() + 3000, ...opts,
}));
const navigate = ctx.ui.router.navigate;
route = { type: "session", sessionID: "ses_root" };
ctx.ui.router.navigate = () => { throw new Error("simulated router failure"); };
sendFocus("failed");
await sleep(650);
check("a consumed request alone never acknowledges the target",
  read()?.supportsFocusReply === true && !existsSync(focusFile) && !read()?.focusRequest && read()?.current === "ses_root");
ctx.ui.router.navigate = () => {};
sendFocus("delayed");
writeFileSync(pinFile, "while-switching");
await sleep(650);
check("no acknowledgement before the route changes and concurrent pin is cancelled",
  !read()?.focusRequest && read()?.cancelledPinRequest === "while-switching");
route = { type: "session", sessionID: "ses_other" };
await sleep(650);
check("an asynchronous route change acknowledges only the latest request",
  read()?.current === "ses_other" && read()?.focusRequest === "delayed");
sendFocus("already-open");
await sleep(650);
check("an already visible session also gets a fresh acknowledgement", read()?.focusRequest === "already-open");
ctx.ui.router.navigate = navigate;
sendFocus("expired", { sessionID: "ses_root", expiresAt: Date.now() - 10 });
await sleep(650);
sendFocus("wrong-client", { sessionID: "ses_root", started: client.started - 100 });
await sleep(650);
check("expired requests and requests for another client cannot navigate", read()?.current === "ses_other");

process.env.TMUX = "tmux-fixture";
route = { type: "session", sessionID: "ses_root" };
writeFileSync(pinFile, "pin-from-tmux");
await sleep(700);
check("a tmux client reports its route without acknowledging a foreground pin",
  read()?.current === "ses_root" && read()?.supportsPin === false && read()?.pinRequest === undefined);

await cleanup();
check("cleanup removes the client file", !existsSync(clientFile));

for (const [name, ok] of checks) console.log(`  ${ok ? "ok  " : "FAIL"} ${name}`);
if (checks.some(([, ok]) => !ok)) process.exitCode = 1;
'
