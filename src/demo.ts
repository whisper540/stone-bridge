export const demo = location.hash === "#demo";
const states = ["C", "D"].map((label) => ({
  id: "demo-" + label,
  label,
  enabled: false,
  removed: false,
  web: false,
  mappedPort: null as number | null,
  codexHidden: false,
  cloudcliPort: null as number | null,
  tools: new Set<string>(label === "C" ? ["gh"] : ["node"]),
  log: "",
}));
export async function simulate(
  op: string,
  input: { site?: { id: string }; action?: string; target_id?: string; before?: boolean; local_port?: number | null },
) {
  if (op === "list")
    return {
      user: "office",
      ready: true,
      standard: true,
      sites: states
        .filter((s) => !s.removed)
        .map((s) => ({
          site: {
            id: s.id,
            label: s.label,
            user: "office",
            host: s.label.toLowerCase() + ".example.invalid",
            port: 22,
            remote: 2222,
            cloudcli_port: s.cloudcliPort,
            enabled: s.enabled,
            revoked: false,
          },
          verified: s.enabled,
          shared: s.enabled,
          message: s.enabled ? "模拟连接已建立" : "模拟连接已断开",
          command: "示例 · " + s.label + "（无实际命令）",
        })),
    };
  if (op === "all") {
    states.forEach((s) => { s.enabled = false; s.mappedPort = null; });
    return;
  }
  const s = states.find((x) => x.id === input.site?.id);
  if (!s) throw Error("体验模式不支持真实配对");
  if (op === "cloudcli-port") {
    s.cloudcliPort = input.local_port ?? null;
    return;
  }
  if (op === "hardware-status" || op === "hardware-live") {
    if (op === "hardware-live" && !s.enabled) return null;
    return [
      "HARDWARE_STATUS_V1",
      `HOST\tdemo-${s.label.toLowerCase()}\tLinux 6.8`,
      "CPU\tAMD EPYC\tx86_64\t4",
      "CPU_USAGE\t32.5",
      "MEMORY\t8388608\t5242880",
      "DISK\t104857600\t46284800\t54476800\t/dev/vda1\t/",
    ].join("\n");
  }
  if (op === "move-site") {
    const target = states.find((x) => !x.removed && x.id === input.target_id);
    if (s.removed || !target) throw Error("找不到要排序的服务器");
    if (s === target) return;
    states.splice(states.indexOf(s), 1);
    states.splice(states.indexOf(target) + (input.before ? 0 : 1), 0, s);
    return;
  }
  if (op === "revoke" || op === "forget-local") {
    s.removed = true;
    return;
  }
  if (op === "start" || op === "stop") {
    s.enabled = op === "start";
    if (!s.enabled) s.mappedPort = null;
    return;
  }
  if (op === "cloudcli-connect" || op === "cloudcli-disconnect" || op === "cloudcli-forward-status") {
    if (op === "cloudcli-connect") {
      s.web = true;
      s.cloudcliPort ??= 59178;
      s.mappedPort ??= s.cloudcliPort;
    } else if (op === "cloudcli-disconnect") {
      s.mappedPort = null;
    }
    return {
      state: !s.mappedPort ? "disconnected" : s.web ? "connected" : "recovering",
      port: s.web ? s.mappedPort : null,
      preferredPort: s.cloudcliPort,
    };
  }
  if (op !== "manage") throw Error("未知操作");
  const [act, job, ...tools] = (input.action || "").replace(/^(job update codex) restart$/, "$1").split(" ");
  if (act === "status")
    return ["gh", "node", "claude", "cloudcli"]
      .map(
        (t) =>
          "ITEM|" +
          t +
          (s.tools.has(t) ? "|managed|unknown|演示版本" : "|missing|unknown|"),
      )
      .concat(
        s.web ? ["WEB_ON"] : [],
        [
          "CODEX_ENTRY_V1",
          "CODEX_SHARED_V1",
          ...(s.tools.has("cloudcli") && !s.codexHidden ? ["CODEX_TERMINAL_ENTRY"] : []),
          s.tools.has("cloudcli") ? `CODEX|cloudcli|${s.codexHidden ? "no" : "yes"}|演示版本` : "CODEX|none|no|",
          "LOG",
          s.log,
        ],
      )
      .join("\n");
  if (act === "job") {
    s.log = tools
      .map((t) => {
        if (t === "codex") {
          if (job === "remove") s.codexHidden = true;
          if (job === "expose") s.codexHidden = false;
          return "模拟 " + job + " · " + t + " 完成";
        }
        if (job === "remove") {
          s.tools.delete(t);
          if (t === "cloudcli") {
            s.web = false;
            s.mappedPort = null;
          }
        } else if (job !== "expose") {
          s.tools.add(t);
        }
        return "模拟 " + job + " · " + t + " 完成";
      })
      .join("\n");
  } else {
    s.web = act !== "stop";
    s.log = s.web ? "模拟服务已启动，体验模式不会打开网页" : "模拟服务已停止";
  }
  return "";
}
