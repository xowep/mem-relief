// mem-relief v2 — инструмент free_memory + GUI (pill со свободной RAM, инфографика кэшей,
// ручные кнопки «Безопасно»/«Глубоко»). Логика очистки: C:\Tools\mem-relief\relief.ps1
// (задача OpenCodeMemRelief /RU SYSTEM или inline-запуск от прав OpenCode).
import { Plugin } from "@opencode/plugin";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { promises as fs } from "node:fs";
import path from "node:path";
import { MemRelief } from "./rpc.js";

const execFileAsync = promisify(execFile);

const BASE = "C:\\Tools\\mem-relief";
const SCRIPT = path.join(BASE, "relief.ps1");
const RESULTS = path.join(BASE, "results");
const REQUEST = path.join(RESULTS, "request.json");
const TASK = "OpenCodeMemRelief";

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

function runPs1(args, timeoutMs) {
  return execFileAsync(
    "powershell.exe",
    ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", SCRIPT, ...args],
    { windowsHide: true, timeout: timeoutMs, maxBuffer: 8 * 1024 * 1024, encoding: "utf8" }
  );
}

async function taskExists() {
  try {
    await execFileAsync("schtasks.exe", ["/Query", "/TN", TASK], { windowsHide: true, timeout: 10000 });
    return true;
  } catch {
    return false;
  }
}

function parseStdoutJson(stdout) {
  const i = stdout.indexOf("{");
  if (i < 0) throw new Error("no JSON in relief.ps1 output");
  return JSON.parse(stdout.slice(i));
}

// общий путь выполнения запроса (инструмент и RPC clean)
async function runRelief(mode, exclude, dryRun, taskName) {
  const jobId = `job-${Date.now()}-${Math.floor(Math.random() * 1e6)}`;
  const req = { jobId, mode, exclude: Array.isArray(exclude) ? exclude : [], dry_run: !!dryRun };

  // dry-run и деградированный путь всегда идут inline (от прав OpenCode)
  const useTask = !dryRun && (await taskExists());

  if (useTask) {
    await fs.mkdir(RESULTS, { recursive: true });
    await fs.writeFile(REQUEST, JSON.stringify(req), "utf8");
    await execFileAsync("schtasks.exe", ["/Run", "/TN", taskName], { windowsHide: true, timeout: 15000 });
    const outFile = path.join(RESULTS, `${jobId}.json`);
    const deadline = Date.now() + 30000;
    while (Date.now() < deadline) {
      try {
        const report = JSON.parse(await fs.readFile(outFile, "utf8"));
        await fs.rm(outFile, { force: true });
        return report;
      } catch {
        await sleep(500);
      }
    }
    throw new Error("таймаут 30 с: задача не вернула отчёт");
  }
  const reqFile = path.join(RESULTS, `plugin-${jobId}.json`);
  await fs.mkdir(RESULTS, { recursive: true });
  await fs.writeFile(reqFile, JSON.stringify(req), "utf8");
  const { stdout } = await runPs1(["-RequestFile", reqFile, "-StdoutOnly"], 60000);
  return parseStdoutJson(stdout);
}

function summarize(rep) {
  if (rep.error) return `mem-relief: ошибка — ${rep.error}`;
  const lines = [];
  const mode = rep.dry_run ? `${rep.mode} (dry-run)` : rep.mode;
  const how = rep.via_task ? "задача SYSTEM" : rep.elevated ? "повышенные права" : "обычные права";
  lines.push(`mem-relief [${mode}, ${how}]: свободно ${rep.free_before_mb} МБ → ${rep.free_after_mb} МБ (освобождено ${rep.freed_mb} МБ).`);
  if (rep.cache_mb && typeof rep.cache_mb.standby_before_mb === "number") {
    const c = rep.cache_mb;
    lines.push(`  кэш: standby ${c.standby_before_mb}→${c.standby_after_mb} МБ, modified ${c.modified_before_mb}→${c.modified_after_mb}, zero ${c.zero_before_mb}→${c.zero_after_mb}, file-cache ${c.filecache_before_mb}→${c.filecache_after_mb} МБ.`);
  }
  for (const op of rep.ops || []) {
    if (op.status !== "ok" && op.status !== "dry_run" && !String(op.status).startsWith("skipped")) {
      lines.push(`  операция ${op.name}: ${op.status}`);
    }
  }
  if (rep.procs && rep.procs.trimmed_count) {
    const top = (rep.top || []).slice(0, 5).map((t) => `${t.name}(-${t.saved_mb ?? "?"} МБ)`).join(", ");
    lines.push(`  сжато рабочих наборов: ${rep.procs.trimmed_count} процессов на ${rep.procs.trim_saved_mb} МБ${top ? `; топ: ${top}` : ""}.`);
  }
  if (rep.hint) lines.push(`  подсказка: ${rep.hint}`);
  return lines.join("\n");
}

export default Plugin.define({
  id: "mem-relief",
  async setup(ctx) {
    const taskName = (ctx.options && ctx.options.task) || TASK;

    // статус для GUI: relief.ps1 -Status (read-only), серверный кэш 5 с,
    // чтобы Add-Type-компиляция в ps1 не гонялась на каждый опрос пилла
    let statusCache = null; // { at, data }
    async function getStatus() {
      if (statusCache && Date.now() - statusCache.at < 5000) return statusCache.data;
      const { stdout } = await runPs1(["-Status"], 30000);
      const data = parseStdoutJson(stdout);
      if (data && data.status) {
        statusCache = { at: Date.now(), data };
        return data;
      }
      throw new Error(data && data.error ? data.error : "status snapshot failed");
    }

    const rpcReg = await ctx.rpc.register(MemRelief, {
      status: async (_input, context) => {
        try {
          return await getStatus();
        } catch (e) {
          const msg = String(e?.message ?? e);
          return context?.error?.("unavailable", msg, { message: msg }) ?? { error: { code: "unavailable", message: msg } };
        }
      },
      clean: async (input, context) => {
        const mode = input.mode === "deep" ? "deep" : "safe";
        try {
          const report = await runRelief(mode, [], false, taskName);
          return { ok: !report.error, text: summarize(report) };
        } catch (e) {
          const msg = String(e?.message ?? e);
          return context?.error?.("failed", msg, { message: msg }) ?? { error: { code: "failed", message: msg } };
        }
      },
    });

    const reg = await ctx.tool.transform((tools) => {
      tools.add({
        name: "free_memory",
        options: { codemode: false },
        description:
          "Освободить оперативную память (аналог Mem Reduct): чистка standby-кэша, modified-списка, системного файлового кэша, " +
          "сверка кэша реестра и склейка дублирующихся страниц (все — нативные NT-вызовы), плюс сжатие рабочих наборов процессов. " +
          "Локальные модели (llama-server, sd-server, whisper-server), сам OpenCode и системные процессы НЕ трогаются. " +
          "Используй, когда генерация изображений падает с 'RAM weight capacity exceeded' или перед генерацией мало свободной RAM (<1.5 ГБ), " +
          "вместо убийства llama-server. mode: 'safe' = только кэш-операции (максимум эффекта, если установлена задача OpenCodeMemRelief — иначе деградирует), " +
          "'deep' = кэш + сжатие рабочих наборов чужих процессов (работает и без задачи; приложения на секунду подтормозят). " +
          "dry_run=true показывает, что будет затронуто, без очистки. exclude — доп. имена процессов-исключений (точное имя, без .exe).",
        input: {
          type: "object",
          properties: {
            mode: { type: "string", enum: ["safe", "deep"], description: "Режим очистки (по умолчанию safe)." },
            exclude: { type: "array", items: { type: "string" }, description: "Дополнительные защищённые процессы." },
            dry_run: { type: "boolean", description: "Только показать эффект, ничего не очищая." },
          },
        },
        execute: async (input) => {
          const mode = input.mode === "deep" ? "deep" : "safe";
          try {
            const report = await runRelief(mode, input.exclude, !!input.dry_run, taskName);
            return { content: summarize(report), metadata: { ok: !report.error, report } };
          } catch (err) {
            return {
              content: `mem-relief: сбой — ${err && err.message ? err.message : String(err)}`,
              metadata: { ok: false },
            };
          }
        },
      });
    });

    return () => {
      reg.dispose();
      rpcReg?.dispose?.();
    };
  },
});
