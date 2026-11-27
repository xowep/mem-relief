// RPC-контракт mem-relief: статус-снимок для инфографики + ручной запуск очистки.
import { Rpc } from "@opencode/plugin/rpc"

const empty = { type: "object", properties: {}, additionalProperties: false }
const message = {
  type: "object",
  properties: { message: { type: "string" } },
  required: ["message"],
  additionalProperties: false,
}

export const MemRelief = Rpc.define({
  id: "mem-relief",
  methods: {
    status: {
      input: empty,
      output: {
        type: "object",
        properties: {
          total_mb: { type: "number" },
          free_mb: { type: "number" },
          used_mb: { type: "number" },
          standby_mb: { type: "number" },
          modified_mb: { type: "number" },
          zero_mb: { type: "number" },
          filecache_mb: { type: "number" },
          task_installed: { type: "boolean" },
          last_job: {
            type: "object",
            properties: {
              ts: { type: "string" },
              mode: { type: "string" },
              freed_mb: { type: "number" },
            },
            additionalProperties: true,
          },
          top: {
            type: "array",
            items: {
              type: "object",
              properties: { name: { type: "string" }, ws_mb: { type: "number" } },
              required: ["name", "ws_mb"],
              additionalProperties: false,
            },
          },
        },
        required: ["total_mb", "free_mb", "standby_mb", "modified_mb", "filecache_mb", "task_installed"],
        additionalProperties: true,
      },
      errors: { unavailable: message },
    },
    clean: {
      input: {
        type: "object",
        properties: { mode: { type: "string", enum: ["safe", "deep"] } },
        required: ["mode"],
        additionalProperties: false,
      },
      output: {
        type: "object",
        properties: {
          ok: { type: "boolean" },
          text: { type: "string" },
        },
        required: ["ok", "text"],
        additionalProperties: true,
      },
      errors: { failed: message },
    },
  },
  events: {},
})
