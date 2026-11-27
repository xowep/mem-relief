// GUI-часть плагина mem-relief: pill со свободной RAM; клик открывает инфографику
// (свободно/standby/modified/файл-кэш) и кнопки ручной очистки «Безопасно»/«Глубоко»
// с двойным подтверждением. Solid + vite-пресет gui() → dist/gui-experimental.cjs.
import { createSignal, onCleanup, For, Show } from "solid-js"
import { ComposerPill, Plugin, Style } from "@opencode/plugin/gui"
import { MemRelief } from "../rpc.js"

type Status = {
  total_mb: number
  free_mb: number
  used_mb: number
  standby_mb: number
  modified_mb: number
  zero_mb: number
  filecache_mb: number
  task_installed: boolean
  last_job?: { ts?: string; mode?: string; freed_mb?: number } | null
  top?: { name: string; ws_mb: number }[]
}

export default Plugin.define({
  i18n: {
    en: {
      "pill.title": "Free memory",
      "bar.free": "Free",
      "bar.standby": "Standby cache",
      "bar.modified": "Modified list",
      "bar.filecache": "System file cache",
      "bar.zero": "Zero page list",
      "clean.safe": "Clean: safe (cache)",
      "clean.deep": "Clean: deep (+working sets)",
      "clean.again": "Click again to confirm",
      "clean.busy": "Cleaning…",
      "task.missing": "SYSTEM task not installed — safe mode is degraded (run install-task.ps1 as admin once)",
      "task.ok": "SYSTEM task installed — full safe mode available",
      "last": "last clean",
      "refresh": "Refresh",
      "error.status": "Cannot read memory status",
      "top.title": "Largest working sets",
    },
    ru: {
      "pill.title": "Свободная память",
      "bar.free": "Свободно",
      "bar.standby": "Standby-кэш",
      "bar.modified": "Modified-список",
      "bar.filecache": "Системный файл-кэш",
      "bar.zero": "Zero-страницы",
      "clean.safe": "Очистить: безопасно (кэш)",
      "clean.deep": "Очистить: глубоко (+раб. наборы)",
      "clean.again": "Нажмите ещё раз для подтверждения",
      "clean.busy": "Очистка…",
      "task.missing": "Задача SYSTEM не установлена — safe-режим деградирован (однократно запустите install-task.ps1 от админа)",
      "task.ok": "Задача SYSTEM установлена — полный safe-режим доступен",
      "last": "последняя чистка",
      "refresh": "Обновить",
      "error.status": "Не удалось получить статус памяти",
      "top.title": "Крупнейшие рабочие наборы",
    },
  },
  setup(ctx) {
    ctx.add(Style, `[data-slot="session-plugin-pill"] span:empty { display: none }`)

    const [st, setSt] = createSignal<Status | undefined>(undefined)
    const [busy, setBusy] = createSignal(false)
    const [confirmKey, setConfirmKey] = createSignal("")
    let confirmT: ReturnType<typeof setTimeout> | undefined

    async function load() {
      try {
        setSt((await ctx.client.rpc(MemRelief).status({})) as Status)
      } catch {
        /* pill stays empty until first success */
      }
    }
    void load()
    const poll = setInterval(() => {
      if (!busy()) void load()
    }, 5000)
    onCleanup(() => clearInterval(poll))
    onCleanup(() => {
      if (confirmT !== undefined) clearTimeout(confirmT)
    })

    function clean(mode: "safe" | "deep") {
      if (busy()) return
      const key = `c:${mode}`
      if (confirmKey() !== key) {
        setConfirmKey(key)
        if (confirmT !== undefined) clearTimeout(confirmT)
        confirmT = setTimeout(() => setConfirmKey(""), 3000)
        return
      }
      setConfirmKey("")
      setBusy(true)
      ctx.client
        .rpc(MemRelief)
        .clean({ mode })
        .then((r) => {
          const res = r as { ok: boolean; text: string }
          ctx.toast.show({
            variant: res.ok ? "success" : "error",
            title: ctx.t("pill.title"),
            description: res.text,
          })
        })
        .catch((e) => {
          ctx.toast.show({
            variant: "error",
            title: ctx.t("pill.title"),
            description: String((e as { message?: string })?.message ?? e),
          })
        })
        .finally(() => {
          setBusy(false)
          void load()
        })
    }

    const gb = (mb: number) => (mb >= 1024 ? `${(mb / 1024).toFixed(2)} ГБ` : `${Math.round(mb)} МБ`)

    const bar = (label: string, mb: number, total: number, color: string) => (
      <div style={{ display: "flex", "align-items": "center", gap: "6px", "font-size": "11px", padding: "2px 0" }} title={`${label}: ${gb(mb)}`}>
        <span style={{ width: "118px", "flex-shrink": "0", color: "rgba(200,200,200,.85)" }}>{label}</span>
        <div style={{ flex: "1", height: "8px", background: "rgba(128,128,128,.18)", "border-radius": "4px", overflow: "hidden" }}>
          <div style={{ height: "100%", width: `${total > 0 ? Math.min(100, (mb / total) * 100) : 0}%`, background: color, "border-radius": "4px" }} />
        </div>
        <span style={{ width: "64px", "text-align": "right", "flex-shrink": "0" }}>{gb(mb)}</span>
      </div>
    )

    const btn: Record<string, string | number> = {
      "font-size": "12px",
      padding: "4px 8px",
      cursor: "pointer",
      border: "1px solid rgba(128,128,128,.4)",
      background: "rgba(128,128,128,.12)",
      color: "inherit",
      "border-radius": "6px",
      width: "100%",
    }
    const btnDeep: Record<string, string | number> = { ...btn, border: "1px solid rgba(224,119,119,.55)", background: "rgba(224,119,119,.14)" }

    ctx.add(ComposerPill, {
      id: "mem-relief",
      order: 30,
      show: () => {
        const s = st()
        if (!s) return undefined
        return {
          label: gb(s.free_mb),
          icon: "waveform",
          tone: s.free_mb < 1536 ? "danger" : undefined,
          title: `${ctx.t("pill.title")}: ${gb(s.free_mb)} / ${gb(s.total_mb)}${s.standby_mb > 1024 ? ` · standby ${gb(s.standby_mb)}` : ""}`,
        }
      },
      menu: () => {
        const s = st()
        const total = s?.total_mb || 0
        return (
          <div
            style={{
              width: "min(420px, calc(100vw - 48px))",
              "max-width": "100%",
              "max-height": "60vh",
              "overflow-y": "auto",
              "overflow-x": "hidden",
              display: "flex",
              "flex-direction": "column",
              gap: "2px",
              "font-size": "12px",
            }}
          >
            <Show when={!s}>
              <div style={{ padding: "6px 0", color: "rgba(200,200,200,.7)" }}>{ctx.t("error.status")}</div>
            </Show>
            <Show when={s}>
              <div style={{ "font-weight": "bold", padding: "2px 0 4px" }}>
                {ctx.t("pill.title")}: {gb(s!.free_mb)} / {gb(s!.total_mb)}
              </div>
              {bar(ctx.t("bar.free"), s!.free_mb, total, "#7ec87e")}
              {bar(ctx.t("bar.standby"), s!.standby_mb, total, "#e0b34a")}
              {bar(ctx.t("bar.filecache"), s!.filecache_mb, total, "#6aa3e0")}
              {bar(ctx.t("bar.modified"), s!.modified_mb, total, "#e07777")}
              <Show when={s!.zero_mb > 64}>{bar(ctx.t("bar.zero"), s!.zero_mb, total, "#9a9a9a")}</Show>
              <div style={{ "margin-top": "6px", display: "flex", gap: "6px" }}>
                <button
                  style={confirmKey() === "c:safe" ? { ...btn, "font-weight": "bold", "border-color": "#e0b34a" } : btn}
                  disabled={busy()}
                  onClick={() => clean("safe")}
                >
                  {busy() ? ctx.t("clean.busy") : confirmKey() === "c:safe" ? ctx.t("clean.again") : ctx.t("clean.safe")}
                </button>
                <button
                  style={confirmKey() === "c:deep" ? { ...btnDeep, "font-weight": "bold" } : btnDeep}
                  disabled={busy()}
                  onClick={() => clean("deep")}
                >
                  {busy() ? ctx.t("clean.busy") : confirmKey() === "c:deep" ? ctx.t("clean.again") : ctx.t("clean.deep")}
                </button>
              </div>
              <Show when={s!.last_job && s!.last_job.ts}>
                <div style={{ padding: "4px 0 0", color: "rgba(200,200,200,.65)", "font-size": "11px" }}>
                  {ctx.t("last")}: {new Date(s!.last_job!.ts!).toLocaleString("ru-RU")} · {s!.last_job!.mode} · +{Math.round(s!.last_job!.freed_mb ?? 0)} МБ
                </div>
              </Show>
              <div style={{ padding: "3px 0 0", color: s!.task_installed ? "rgba(126,200,126,.8)" : "rgba(224,179,74,.9)", "font-size": "11px" }}>
                {s!.task_installed ? ctx.t("task.ok") : ctx.t("task.missing")}
              </div>
              <Show when={(s!.top || []).length > 0}>
                <div style={{ "border-top": "1px solid rgba(128,128,128,.25)", "margin-top": "5px", "padding-top": "4px", "font-weight": "bold", "font-size": "11px" }}>
                  {ctx.t("top.title")}
                </div>
                <For each={s!.top || []}>
                  {(p) => (
                    <div style={{ display: "flex", "font-size": "11px", padding: "1px 0" }}>
                      <span style={{ flex: "1", overflow: "hidden", "white-space": "nowrap", "text-overflow": "ellipsis" }}>{p.name}</span>
                      <span style={{ "flex-shrink": "0" }}>{Math.round(p.ws_mb)} МБ</span>
                    </div>
                  )}
                </For>
              </Show>
            </Show>
            <div style={{ "border-top": "1px solid rgba(128,128,128,.2)", "margin-top": "5px", padding: "3px 0" }}>
              <button style={btn} onClick={() => void load()}>
                {ctx.t("refresh")}
              </button>
            </div>
          </div>
        )
      },
    })
  },
})
