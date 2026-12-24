import { mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

// Runs inside each OpenCode terminal client. The server plugin cannot know which terminal shows a
// session, so every client publishes what it shows and handles local focus and pin requests.
const HOME = process.env.PITWALL_HOME || join(homedir(), ".pitwall")
const CLIENTS = join(HOME, "opencode", "clients")
const FOCUS = join(HOME, "opencode", "focus")
const PIN = join(HOME, "opencode", "pin")
const POLL_MS = 300
const SAFE = /^[A-Za-z0-9_.-]{1,128}$/

function attempt<T>(fn: () => T): T | undefined {
  try {
    return fn()
  } catch {
    return undefined
  }
}

function rootOf(ctx: any, sessionID: string): string {
  const root = attempt(() => ctx.data.session.root(sessionID))
  return typeof root === "string" && root ? root : sessionID
}

/// The root sessions this client shows and has open as tabs; Pitwall lists root sessions only.
function snapshot(ctx: any, started: number) {
  const route = attempt(() => ctx.ui.router.current())
  const current = route?.type === "session" && typeof route.sessionID === "string" ? rootOf(ctx, route.sessionID) : null
  const tabs = attempt(() => ctx.ui.tabs.enabled() ? ctx.ui.tabs.list() : []) ?? []
  return {
    v: 1,
    pid: process.pid,
    started,
    terminal: process.env.TERM_PROGRAM ?? null,
    cwd: ctx.location?.directory ?? process.cwd(),
    current,
    tabs: [...new Set(tabs.map((tab: any) => tab?.sessionID).filter((id: unknown) => typeof id === "string")
      .map((id: string) => rootOf(ctx, id)))],
    supportsPin: !process.env.TMUX,
    supportsFocusReply: true,
  }
}

function takeRequest(file: string): string | undefined {
  const value = attempt(() => readFileSync(file, "utf8").trim())
  if (value === undefined) return undefined
  attempt(() => rmSync(file, { force: true }))
  return value
}

type FocusRequest = { sessionID: string; token?: string; expiresAt?: number }

function takeFocus(file: string, started: number): FocusRequest | undefined {
  const value = takeRequest(file)
  if (!value) return
  if (SAFE.test(value)) return { sessionID: value } // 旧版 Pitwall 只写会话 ID。
  const request = attempt(() => JSON.parse(value))
  const now = Date.now()
  if (request?.v === 1 && request.started === started && typeof request.token === "string" && SAFE.test(request.token)
      && typeof request.sessionID === "string" && SAFE.test(request.sessionID)
      && Number.isSafeInteger(request.expiresAt) && request.expiresAt > now && request.expiresAt <= now + 3000) return request
}

function focus(ctx: any, sessionID: string) {
  const tabs = attempt(() => ctx.ui.tabs.enabled()) === true
  if (tabs && attempt(() => ctx.ui.tabs.focus(sessionID)) === true) return
  attempt(() => ctx.ui.router.navigate({ type: "session", sessionID }))
}

export default {
  id: "pitwall",
  setup(ctx: any) {
    const started = Math.round(Date.now() - process.uptime() * 1000)
    const clientFile = join(CLIENTS, `${process.pid}.json`)
    const focusFile = join(FOCUS, String(process.pid))
    const pinFile = join(PIN, String(process.pid))
    let written = ""
    let pending: FocusRequest | undefined
    // A request left for an earlier process with this pid is not for this client.
    attempt(() => rmSync(focusFile, { force: true }))
    attempt(() => rmSync(pinFile, { force: true }))
    const tick = () => {
      const request = takeFocus(focusFile, started)
      const pin = takeRequest(pinFile)
      const pinRequest = pin && SAFE.test(pin) ? pin : undefined
      if (request) {
        pending = request.token ? request : undefined
        focus(ctx, request.sessionID)
      }
      const state = snapshot(ctx, started)
      if (pending?.expiresAt && Date.now() >= pending.expiresAt) pending = undefined
      // 焦点切换可能异步完成。只有客户端实际显示目标根会话时才确认。
      const focusRequest = pending && state.current === pending.sessionID ? pending.token : undefined
      const text = JSON.stringify({ ...state, focusRequest })
      // A pending focus request can change the route after the pin shortcut was pressed.
      const pinReply = pinRequest && state.supportsPin
        ? (request || (pending && !focusRequest) ? { cancelledPinRequest: pinRequest } : { pinRequest })
        : undefined
      if (!pinReply && text === written) return
      const saved = attempt(() => {
        mkdirSync(CLIENTS, { recursive: true })
        const report = pinReply ? JSON.stringify({ ...state, focusRequest, ...pinReply }) : text
        writeFileSync(`${clientFile}.tmp`, report)
        renameSync(`${clientFile}.tmp`, clientFile)
        return true
      })
      if (saved) written = text
    }
    tick()
    const timer = setInterval(() => attempt(tick), POLL_MS)
    attempt(() => timer.unref())
    const remove = () => {
      attempt(() => rmSync(clientFile, { force: true }))
      attempt(() => rmSync(focusFile, { force: true }))
      attempt(() => rmSync(pinFile, { force: true }))
    }
    process.once("exit", remove)
    return () => {
      clearInterval(timer)
      process.off("exit", remove)
      remove()
    }
  },
}
