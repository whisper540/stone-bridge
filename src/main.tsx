import { demo, simulate } from "./demo";
import { AppUpdate } from "./AppUpdate";
import { ServerHardware } from "./ServerHardware";
import React, { useState, useEffect, useId, useRef } from "react";
import { createRoot } from "react-dom/client";
import { invoke } from "@tauri-apps/api/core";
import { open } from "@tauri-apps/plugin-dialog";
import { openUrl } from "@tauri-apps/plugin-opener";
import { isEnabled, enable, disable } from "@tauri-apps/plugin-autostart";
import {
  Plus,
  Network,
  Monitor,
  Server,
  ArrowLeft,
  Copy,
  ShieldCheck,
  Box,
  SquareTerminal,
  GripVertical,
  Eye,
  EyeOff,
} from "lucide-react";
import "./style.css";
const blank = {
  id: "new",
  alias: "",
  custom_alias: "",
  label: "C",
  host: "",
  port: 22,
  user: "office",
  admin: "root",
  remote: 2222,
  cloudcli_port: null as number | null,
  pin: "",
  enabled: false,
  revoked: false,
};
type Site = typeof blank;
type Row = { site: Site; message: string; verified: boolean; shared: boolean; command: string };
type Data = { user: string; standard: boolean; ready: boolean; sites: Row[] };
function isDropBefore(event: React.DragEvent<HTMLElement>) {
  const bounds = event.currentTarget.getBoundingClientRect();
  return event.clientY < bounds.top + bounds.height / 2;
}
const call = <T = unknown,>(op: string, input: object = {}) =>
  demo
    ? (simulate(op, input) as Promise<T>)
    : invoke<T>("office", { op, input });
function App() {
  const [data, set] = useState<Data>(),
    [err, error] = useState(""),
    [page, go] = useState(""),
    [auto, setAuto] = useState(false),
    [pending, busy] = useState(""),
    [removal, setRemoval] = useState<Site>(),
    [typedName, setTypedName] = useState(""),
    [renameSite, setRenameSite] = useState<Site>(),
    [upgrade, upgradeSite] = useState<Site>();
  const [dragging, setDragging] = useState<string>();
  const [dropTarget, setDropTarget] = useState<{ id: string; before: boolean }>();
  const [savingOrder, setSavingOrder] = useState(false);
  const refreshSequence = useRef(0);
  const refresh = () => {
    const sequence = ++refreshSequence.current;
    return call<Data>("list")
      .then((latest) => { if (sequence === refreshSequence.current) set(latest); })
      .catch((e) => { if (sequence === refreshSequence.current) error(String(e)); });
  };
  useEffect(() => {
    refresh();
    isEnabled()
      .then(setAuto)
      .catch((e) => error(String(e)));
    const t = setInterval(refresh, 3000);
    return () => clearInterval(t);
  }, []);
  async function act(op: string, site?: Site) {
    if (
      (op === "revoke" || op === "forget-local") &&
      (!site || site.id !== removal?.id || typedName !== site.label)
    )
      return;
    busy(site?.id || "all");
    error("");
    try {
      await call(op, { site });
    } catch (e) {
      error(String(e));
    } finally {
      busy("");
      refresh();
    }
  }
  function endDrag() {
    setDragging(undefined);
    setDropTarget(undefined);
  }
  async function moveSite(id: string, targetId: string, before: boolean) {
    endDrag();
    if (savingOrder || id === targetId) return;
    setSavingOrder(true);
    error("");
    try {
      await call("move-site", { site: { id }, target_id: targetId, before });
      await refresh();
    } catch (e) {
      error(String(e));
    } finally {
      setSavingOrder(false);
    }
  }
  const row = data?.sites.find((r) => r.site.id === page);
  return (
    <>
      <aside>
        <h2>
          <Network />
          stone-bridge
        </h2>
        <small>工作空间</small>
        <button className={!page ? "sidebar-nav chosen" : "sidebar-nav"} onClick={() => go("")}>
          <Monitor aria-hidden="true" />
          <span>连接总览</span>
        </button>
        {data?.sites.map((r) => (
          <button
            disabled={r.site.revoked}
            key={r.site.id}
            className={r.site.id === page ? "sidebar-nav chosen" : "sidebar-nav"}
            title={"管理 " + r.site.label}
            onClick={() => go(r.site.id)}
          >
            <Server aria-hidden="true" />
            <span>管理 {r.site.label}</span>
          </button>
        ))}
        <footer>
          {(demo || data?.sites.length === 0) && (
            <button
              className="chosen"
              onClick={() => {
                location.hash = demo ? "" : "demo";
                location.reload();
              }}
            >
              {demo ? "退出体验" : "离线体验 C / D"}
            </button>
          )}
          <small>本机 B · {data?.user}</small>
          <label>
            <input
              type="checkbox"
              disabled={demo}
              checked={auto}
              onChange={() =>
                (auto ? disable() : enable())
                  .then(() => setAuto(!auto))
                  .catch((e) => error(String(e)))
              }
            />
            登录后自动启动
          </label>
          {!demo && <AppUpdate />}
        </footer>
      </aside>
      <main>
        {demo && (
          <div className="warning">
            离线体验 · C 和 D
            均为模拟数据，不会连接服务器、安装软件或打开网页。退出后重置。
          </div>
        )}
        {err && (
          <div className="warning" onClick={() => error("")}>
            {err} ×
          </div>
        )}
        {row ? (
          <Manage key={row.site.id} site={row.site} shared={row.shared} back={() => go("")} />
        ) : (
          <>
            <header>
              <div>
                <small>本机 B / 反向 SSH</small>
                <h1>连接总览</h1>
              </div>
              <button
                className="primary"
                disabled={demo || !data?.ready || !data.standard}
                onClick={() => go("new")}
              >
                <Plus />
                添加服务器
              </button>
            </header>
            <section>
              <h2>
                <ShieldCheck />
                本机环境
              </h2>
              <p>
                {data?.ready
                  ? "独立 OpenSSH 组件齐全"
                  : "正在检查组件或组件缺失"}
                　·　{data?.user} {data?.standard ? "（非提权运行）" : ""}
              </p>
              {data && !data.standard && (
                <div className="warning">
                  请使用当前账户直接双击打开应用。Windows 请勿选择“以管理员身份运行”，
                  macOS 请勿通过 sudo 或 root 启动。账户名支持小写英文、数字、短横线和下划线。
                </div>
              )}
              <p>
                已授权的 AI
                可用此账户读写文件、运行命令和脚本。退出应用会断开连接。
              </p>
            </section>
            <header>
              <h2>云服务器 · {data?.sites.length || 0}</h2>
              <button
                disabled={!!pending || !data?.sites.some((r) => r.site.enabled)}
                onClick={() => act("all")}
              >
                全部断开
              </button>
            </header>
            {!data?.sites.length && (
              <section className="empty">
                <Network size={40} />
                <h2>从添加第一台服务器开始</h2>
                <p>
                  分别添加 C 和 D，核对主机指纹后部署。两台服务器可以独立连接。
                </p>
              </section>
            )}
            {data?.sites.map(({ site: s, verified, message, command }, index) => (
              <section
                key={s.id}
                className="server-card"
                data-drop={dropTarget?.id === s.id ? (dropTarget.before ? "before" : "after") : undefined}
                data-dragging={dragging === s.id || undefined}
                onDragOver={(event) => {
                  if (!dragging || dragging === s.id || savingOrder) return;
                  event.preventDefault();
                  event.dataTransfer.dropEffect = "move";
                  const before = isDropBefore(event);
                  if (dropTarget?.id !== s.id || dropTarget.before !== before) {
                    setDropTarget({ id: s.id, before });
                  }
                }}
                onDragLeave={(event) => {
                  if (event.relatedTarget instanceof Node && event.currentTarget.contains(event.relatedTarget)) return;
                  setDropTarget((target) => target?.id === s.id ? undefined : target);
                }}
                onDrop={(event) => {
                  if (!dragging || dragging === s.id) return;
                  event.preventDefault();
                  void moveSite(dragging, s.id, isDropBefore(event));
                }}
              >
                <header>
                  <h2>
                    {data.sites.length > 1 && (
                      <button
                        type="button"
                        className="server-order-handle"
                        draggable={!savingOrder}
                        aria-disabled={savingOrder}
                        aria-label={`调整 ${s.label} 的顺序`}
                        title="拖动调整顺序，或聚焦后按上下方向键"
                        onDragStart={(event) => {
                          event.dataTransfer.effectAllowed = "move";
                          event.dataTransfer.setData("text/plain", s.id);
                          setDragging(s.id);
                        }}
                        onDragEnd={endDrag}
                        onKeyDown={(event) => {
                          const up = event.key === "ArrowUp";
                          if (!up && event.key !== "ArrowDown") return;
                          event.preventDefault();
                          const target = data.sites[index + (up ? -1 : 1)];
                          if (target) void moveSite(s.id, target.site.id, up);
                        }}
                      >
                        <GripVertical aria-hidden="true" />
                      </button>
                    )}
                    <Server />
                    {s.label}
                  </h2>
                  <b>
                    {s.revoked
                      ? "云端待清理"
                      : verified
                        ? "已连接"
                        : message.startsWith("等待更新管理脚本")
                          ? "等待更新"
                          : s.enabled
                            ? "正在连接或重连"
                            : "未连接"}
                  </b>
                </header>
                <p>
                  {s.user}@{s.host}:{s.port}　·　回连端口 {s.remote}
                </p>
                <p>{message}</p>
                {verified && (
                  <>
                    <small>
                      在 {s.label} 上以 {s.user} 运行
                    </small>
                    {!demo && !s.alias && (
                      <button onClick={() => upgradeSite(s)}>
                        升级为 stone-bridge 回连命令
                      </button>
                    )}
                    <div className="code">
                      <code>{command}</code>
                      <button
                        onClick={async () => {
                          try {
                            await navigator.clipboard.writeText(command);
                            error("命令已复制");
                          } catch {
                            error("请手动复制命令");
                          }
                        }}
                      >
                        <Copy />
                        复制
                      </button>
                    </div>
                  </>
                )}
                <div className="actions">
                  {!s.revoked && (
                    <>
                      <button className="primary" onClick={() => go(s.id)}>
                        管理 {s.label}
                      </button>
                      {!demo && (
                        <button
                          disabled={!!pending}
                          onClick={() => setRenameSite(s)}
                        >
                          修改回连名称
                        </button>
                      )}
                      <button
                        disabled={!!pending}
                        onClick={() => act(s.enabled ? "stop" : "start", s)}
                      >
                        {s.enabled ? "断开" : "建立反向隧道"}
                      </button>
                    </>
                  )}
                  <button
                    className="danger"
                    disabled={!!pending}
                    onClick={() => {
                      setTypedName("");
                      setRemoval(s);
                    }}
                  >
                    {s.revoked ? "处理待清理绑定" : "解除绑定"}
                  </button>
                </div>
              </section>
            ))}
            {removal && (
              <div className="overlay">
                <section
                  role="dialog"
                  aria-modal="true"
                  aria-label="确认解除绑定"
                >
                  <h2>解除绑定</h2>
                  <p>
                    {removal.user}@{removal.host} ·
                    解除后，本机将删除这台服务器的配对密钥和连接记录。恢复访问需要重新部署。
                  </p>
                  <p>服务器离线或已释放时，可以选择「仅从本机移除」。云端的授权记录需要到服务器上清理。</p>
                  <label>
                    输入服务器名称 {removal.label} 以确认
                    <input
                      autoFocus
                      value={typedName}
                      autoComplete="off"
                      onChange={(e) => setTypedName(e.target.value)}
                    />
                  </label>
                  <div className="actions flex-wrap">
                    <button onClick={() => setRemoval(undefined)}>取消</button>
                    <button
                      disabled={
                        !!pending || !typedName || typedName !== removal.label
                      }
                      onClick={() => {
                        void act("revoke", removal);
                        setRemoval(undefined);
                        setTypedName("");
                      }}
                    >
                      {removal.revoked ? "重试云端清理" : "解除绑定并清理云端"}
                    </button>
                    <button
                      className="danger"
                      disabled={!!pending || !typedName || typedName !== removal.label}
                      onClick={() => {
                        void act("forget-local", removal);
                        setRemoval(undefined);
                        setTypedName("");
                      }}
                    >
                      仅从本机移除
                    </button>
                  </div>
                </section>
              </div>
            )}
            {renameSite && (
              <RenameAlias
                site={renameSite}
                close={() => {
                  setRenameSite(undefined);
                  void refresh();
                }}
                manage={() => {
                  go(renameSite.id);
                  setRenameSite(undefined);
                }}
              />
            )}
            {upgrade && (
              <Pair
                name={upgrade.label}
                existing={upgrade}
                close={() => {
                  upgradeSite(undefined);
                  refresh();
                }}
              />
            )}
            {page === "new" && (
              <Pair
                name={data?.sites.some((r) => r.site.label === "C") ? "D" : "C"}
                close={(message) => {
                  if (message) error(message);
                  go("");
                  refresh();
                }}
              />
            )}
          </>
        )}
      </main>
    </>
  );
}
function RenameAlias({
  site,
  close,
  manage,
}: {
  site: Site;
  close: () => void;
  manage: () => void;
}) {
  const currentName = site.custom_alias || site.alias || site.id;
  const [name, setName] = useState(currentName);
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState("");
  const normalized = name.trim().toLowerCase();
  const valid = /^[a-z0-9_][a-z0-9_-]{0,31}$/.test(normalized);

  async function save(e: React.FormEvent<HTMLFormElement>) {
    e.preventDefault();
    if (!valid || saving) return;
    setSaving(true);
    setMessage("");
    try {
      await call("rename-alias", { site, custom_alias: normalized });
      close();
    } catch (error) {
      setMessage(String(error));
    } finally {
      setSaving(false);
    }
  }

  return (
    <div className="overlay">
      <section role="dialog" aria-modal="true" aria-label="修改回连名称">
        <h2>修改回连名称</h2>
        <form onSubmit={save}>
          <p>
            {site.label} · 当前名称 <code>{currentName}</code>
          </p>
          <label>
            新名称
            <input
              value={name}
              placeholder={currentName}
              disabled={saving}
              onChange={(e) => setName(e.target.value)}
              autoComplete="off"
              spellCheck={false}
            />
          </label>
          <p>
            英文字母、数字、短横线和下划线，最多 32
            个字符。服务器上的配对目录会直接改名，只保留一个目录；旧名称的命令随即失效，请改用新命令。保存时回连会重新连接一次。
          </p>
          {message && (
            <p className="warning" role="alert">
              {message}
            </p>
          )}
          <div className="actions">
            <button type="button" disabled={saving} onClick={close}>
              取消
            </button>
            {message.includes("版本较旧") && (
              <button type="button" onClick={manage}>
                前往服务器环境
              </button>
            )}
            <button
              type="submit"
              className="primary"
              disabled={!valid || saving}
            >
              {saving ? "正在保存…" : "保存名称"}
            </button>
          </div>
        </form>
      </section>
    </div>
  );
}
const browserActions = {
  install: "安装 Chrome",
  update: "更新 Chrome",
  remove: "卸载 Chrome",
};
type BrowserAction = keyof typeof browserActions;
const systemActions = {
  "ubuntu-update": "更新软件（Ubuntu）",
  "xui-install": "安装 3X-UI面板",
  "xui-remove": "卸载 3X-UI面板",
  "xui-info": "读取连接信息",
  "xui-domain": "设置域名",
};
type SystemAction = keyof typeof systemActions;
type PanelInfo = Partial<Record<
  "username" | "password" | "port" | "webPath" | "database" | "url" | "apiToken" | "domain",
  string
>> & { cacheSaved?: boolean };
function validPanelDomain(domain: string) {
  const labels = domain.split(".");
  const suffix = labels.at(-1) || "";
  return domain.length <= 253 && labels.length > 1 && suffix.length >= 2 &&
    /[a-z]/.test(suffix) &&
    labels.every((label) => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label));
}
function PanelSecret({ label, value }: { label: string; value?: string }) {
  const [visible, setVisible] = useState(false);
  return (
    <div className="flex items-center gap-2">
      <span>{label}</span>
      <code className="break-all">{value ? visible ? value : "••••••••" : "无安装记录"}</code>
      {value && (
        <button type="button" aria-label={(visible ? "隐藏" : "显示") + label}
          aria-pressed={visible} onClick={() => setVisible(!visible)}>
          {visible ? <EyeOff aria-hidden="true" /> : <Eye aria-hidden="true" />}
        </button>
      )}
    </div>
  );
}
function PanelConnection({ info, domain }: { info: PanelInfo; domain?: string }) {
  const host = info.domain || domain;
  const path = info.webPath ? "/" + info.webPath.replace(/^\/+/, "") : "/";
  const domainUrl = host && validPanelDomain(host) && /^\d{1,5}$/.test(info.port || "")
    ? `https://${host}:${info.port}${path}`
    : undefined;
  return (
    <div className="mt-3 grid gap-2">
      <div>用户名 <code>{info.username || "无安装记录"}</code></div>
      <PanelSecret label="密码" value={info.password} />
      <div>端口 <code>{info.port || "—"}</code></div>
      <div>面板路径 <code>{info.webPath || "—"}</code></div>
      <div>数据库 <code>{info.database || "—"}</code></div>
      <div>原访问地址 <code className="break-all">{info.url || "—"}</code></div>
      {domainUrl && <div>域名访问地址 <code className="break-all">{domainUrl}</code></div>}
      <PanelSecret label="API Token" value={info.apiToken} />
      <p>用户名、密码和 API Token 来自安装记录。若已在面板中修改，以面板当前设置为准。</p>
      {info.cacheSaved === false && <p className="warning">本机凭据存储暂不可用，本次连接信息仅在当前页面保留。</p>}
    </div>
  );
}
function PasswordField({
  label,
  autoComplete,
  value,
  onChange,
}: {
  label: React.ReactNode;
  autoComplete: "off" | "new-password";
  value: string;
  onChange: (value: string) => void;
}) {
  const id = useId();
  const [visible, setVisible] = useState(false);
  const toggleLabel = visible ? "隐藏密码" : "显示密码";
  return (
    <div>
      <label htmlFor={id}>{label}</label>
      <div className="password-input">
        <input
          id={id}
          type={visible ? "text" : "password"}
          autoComplete={autoComplete}
          autoCapitalize="none"
          spellCheck={false}
          value={value}
          onChange={(event) => {
            const next = event.currentTarget.value;
            if (!next) setVisible(false);
            onChange(next);
          }}
        />
        <button type="button" className="password-toggle" aria-controls={id}
          aria-label={toggleLabel} title={toggleLabel} onClick={() => setVisible(!visible)}>
          {visible ? <EyeOff aria-hidden="true" /> : <Eye aria-hidden="true" />}
        </button>
      </div>
    </div>
  );
}

function Pair({
  name,
  close,
  existing,
  refreshManager = false,
  refreshAsUser = false,
  desktop = false,
  browserAction,
  systemAction,
  onPanelInfo,
  changePassword = false,
}: {
  name: string;
  close: (message?: string) => void;
  changePassword?: boolean;
  existing?: Site;
  refreshManager?: boolean;
  refreshAsUser?: boolean;
  desktop?: boolean;
  browserAction?: BrowserAction;
  systemAction?: SystemAction;
  onPanelInfo?: (info: PanelInfo) => void;
}) {
  const [s, set] = useState(existing || { ...blank, label: name }),
    [password, pwd] = useState(""),
    [identity, key] = useState(""),
    [err, error] = useState(""),
    [loading, busy] = useState(false);
  const [creating, setCreating] = useState(false),
    [userPassword, setUserPassword] = useState(""),
    [repeat, setRepeat] = useState("");
  const [packageVersion, setPackageVersion] = useState("");
  const [aliasInput, setAliasInput] = useState("");
  const alias = aliasInput.trim().toLowerCase();
  const invalidAlias = !existing && !!alias && !/^[a-z0-9_][a-z0-9_-]{0,31}$/.test(alias);
  const [domainInput, setDomainInput] = useState("");
  const packageDomain = domainInput.trim().toLowerCase().replace(/\.$/, "");
  const invalidDomain = systemAction === "xui-domain" && !validPanelDomain(packageDomain);
  const releaseVersion = packageVersion.trim().replace(/^v/, "");
  const invalidVersion = systemAction === "xui-install" && !!packageVersion.trim() &&
    (releaseVersion.length > 31 || !/^\d+\.\d+\.\d+$/.test(releaseVersion));
  const passwordForm = changePassword || creating;
  const mismatch = userPassword !== repeat;
  const invalid =
    passwordForm &&
    (mismatch ||
      ((changePassword || userPassword.length > 0) &&
        (!userPassword.trim() ||
          new TextEncoder().encode(userPassword).length > 511)));
  async function next() {
    if (invalid || invalidVersion || invalidDomain || invalidAlias || loading) return;
    busy(true);
    error("");
    try {
      if (!s.pin) {
        set({ ...s, pin: await call<string>("fingerprint", { site: s }) });
        return;
      }
      const input = { site: s, password, identity };
      if (systemAction) {
        const request = {
          ...input,
          action: systemAction,
          package_version: releaseVersion ? "v" + releaseVersion : "",
          package_domain: packageDomain,
        };
        if (systemAction === "xui-info") {
          onPanelInfo?.(await call<PanelInfo>("system_package", request));
          close();
        } else if (systemAction === "xui-domain") {
          const cached = await call<PanelInfo | null>("xui-info-cache", { site: s }).catch(() => null);
          const info = cached ?? await call<PanelInfo>("system_package", {
            ...input,
            action: "xui-info",
          });
          const message = await call<string>("system_package", request);
          onPanelInfo?.(info);
          close(message);
        } else {
          close(await call<string>("system_package", request));
        }
        return;
      }
      if (browserAction) {
        close(
          await call<string>("browser_package", {
            ...input,
            action: browserAction,
          }),
        );
        return;
      }
      if (desktop) {
        close(await call<string>("rdp_install", input));
        return;
      }
      if (changePassword) {
        await call("set_password", { ...input, user_password: userPassword });
        close(
          "已设置 " + s.user + " 的系统密码。SSH 登录策略和回连密钥保持不变。",
        );
        return;
      }
      if (existing) {
        await call(refreshAsUser ? "refresh-user" : refreshManager ? "refresh" : "upgrade", input);
        close(refreshManager ? "云端管理脚本已更新。" : undefined);
        return;
      }
      const result = await call<{ missing?: boolean; warning?: string }>(
        "prepare",
        creating
          ? { ...input, custom_alias: alias, create: true, user_password: userPassword }
          : { ...input, custom_alias: alias },
      );
      if (result.missing) {
        setCreating(true);
        return;
      }
      close(
        result.warning ||
          (creating && userPassword
            ? "已创建普通用户并设置密码，正在验证回连。"
            : undefined),
      );
    } catch (e) {
      error(String(e));
    } finally {
      busy(false);
    }
  }
  return (
    <div className="overlay">
      <section>
        <h2>
          <Server />
          {systemAction ? systemActions[systemAction] : browserAction
            ? browserActions[browserAction]
            : desktop
              ? "安装 Xfce 远程桌面"
              : changePassword
                ? "设置 / 修改普通用户密码"
                : creating
                  ? "确认创建普通用户"
                  : refreshManager
                    ? "更新云端管理脚本"
                    : existing
                      ? "升级回连命令"
                      : "添加 Ubuntu 服务器"}
        </h2>
        <p>
          {systemAction ? (
            <>
              {s.label} · 使用管理员 {s.admin} 执行。
              {systemAction === "ubuntu-update"
                ? "刷新软件源，更新已安装的软件包，并确保已安装 sudo 和 curl。服务可能短暂重启。"
                : systemAction === "xui-remove"
                  ? "将卸载面板、停止 Xray，并直接删除 SQLite 数据库和面板配置。"
                  : systemAction === "xui-info"
                    ? "验证后读取面板的安装记录。"
                    : systemAction === "xui-domain"
                      ? "使用 Let's Encrypt 申请并应用证书。域名需指向这台服务器，且公网 TCP 80 可访问。"
                      : "使用 SQLite 和随机面板端口，为公网 IPv4 申请 HTTPS 证书（ACME TCP 80）。"}
            </>
          ) : browserAction ? (
            <>
              {s.label} · 使用管理员 {s.admin} 处理系统软件包。
              {browserAction === "remove"
                ? "将卸载整台服务器上的 Chrome，保留用户浏览器数据。"
                : "从 Google 下载并安装 Chrome 稳定版。"}
            </>
          ) : desktop ? (
            <>
              将在 {s.label}（{s.host}）使用管理员 {s.admin} 安装系统软件并启用
              xrdp 开机启动。桌面账号为 {s.user}。服务默认监听 TCP
              3389，服务器上其他可登录账号也可能使用。请先在云安全组中将来源限制为你的公网
              IP。应用不会修改防火墙或安全组。管理员凭据仅用于本次安装。
            </>
          ) : passwordForm ? (
            <>
              <strong>
                {s.label} · {s.user}@{s.host}:{s.port}
              </strong>
              <br />
              {creating
                ? "服务器上没有此账号。两栏留空将仅使用密钥。"
                : "管理员 " +
                  s.admin +
                  " 验证通过后会覆盖该普通用户原密码，无需输入旧密码。"}
            </>
          ) : refreshAsUser ? (
            "使用 " + s.user + " 的普通账号 SSH 密码或私钥，更新 " + s.host +
            " 上此配对的管理脚本。此操作不会安装软件或修改回连配置。"
          ) : refreshManager ? (
            "当前服务器使用旧版脚本。验证 " +
            s.admin +
            " 后，仅更新 " +
            s.host +
            " 上 " +
            s.user +
            " 的管理脚本。不会更改回连命令或重新安装软件。管理员凭据只用于本次更新。"
          ) : existing ? (
            "将在 " +
            s.host +
            " 为 " +
            s.user +
            " 新增主机名别名，更新配套管理脚本，保留原命令和密钥。管理员 " +
            s.admin +
            " 仅用于本次升级。"
          ) : (
            "首次部署将配置专用 SSH 密钥和普通账号管理脚本。管理员密码仅本次使用。"
          )}
        </p>
        <fieldset disabled={loading} className="grid grid-cols-2 gap-3">
          {passwordForm && (
            <>
              <PasswordField
                label={"普通用户新密码" + (creating ? "（可选）" : "")}
                autoComplete="new-password"
                value={userPassword}
                onChange={setUserPassword}
              />
              <PasswordField
                label="确认新密码"
                autoComplete="new-password"
                value={repeat}
                onChange={setRepeat}
              />
              <div className="col-span-2">
                {mismatch && repeat && (
                  <p className="danger">两次输入的密码不一致</p>
                )}
                {userPassword.length > 0 &&
                  (!userPassword.trim() ||
                    new TextEncoder().encode(userPassword).length > 511) && (
                    <p className="danger">密码不能全为空格或超过 511 字节。</p>
                  )}
                <p>
                  密码仅用于本次操作。请设置独立的强密码。能否通过 SSH
                  使用密码登录取决于服务器现有策略。软件继续使用密钥。
                </p>
              </div>
            </>
          )}
          {!existing &&
            !creating &&
            (
              [
                ["label", "服务器名称"],
                ["host", "IP 或域名"],
                ["port", "SSH 端口"],
                ["remote", "回连端口"],
                ["admin", "管理员"],
                ["user", "普通用户"],
              ] as const
            ).map(([k, label]) => (
              <label key={k}>
                {label}
                <input
                  value={s[k]}
                  onChange={(e) =>
                    set({
                      ...s,
                      [k]:
                        typeof s[k] === "number"
                          ? Number(e.target.value)
                          : e.target.value,
                      pin: "",
                    })
                  }
                />
              </label>
            ))}
          {!existing && !creating && (
            <label className="col-span-2">
              回连名称（选填）
              <input
                value={aliasInput}
                placeholder="留空使用默认名称：主机名-序号"
                autoComplete="off"
                spellCheck={false}
                autoCapitalize="none"
                onChange={(e) => setAliasInput(e.target.value)}
              />
            </label>
          )}
          {invalidAlias && (
            <p className="danger col-span-2">
              回连名称仅支持英文字母、数字、短横线和下划线，最多 32 个字符，不能以短横线开头。
            </p>
          )}
          <PasswordField
            key={identity}
            label={(refreshAsUser
              ? identity ? "普通用户 SSH 私钥口令（可留空）" : "普通用户 SSH 密码"
              : identity ? "管理员私钥口令（可留空）" : "管理员密码") +
              (passwordForm ? " · " + s.admin : "")}
            autoComplete="off"
            value={password}
            onChange={pwd}
          />
          <label>
            认证方式
            <button
              onClick={async () => {
                key(identity ? "" : (await open()) || "");
                pwd("");
              }}
            >
              {identity ? "改用密码" : "选择 SSH 私钥"}
            </button>
          </label>
        </fieldset>
        {identity && <p>{identity}{!refreshAsUser && " · 非 root 账号需要免密 sudo"}</p>}
        {s.pin && !existing && !creating && (
          <div className="warning">
            请与服务器控制台核对主机指纹，确认后将授权此服务器使用本机当前账户执行命令、读写文件，包括个人数据。请只授权可信的服务器。
            <br />
            {s.pin}
          </div>
        )}
        {systemAction === "xui-install" && (
          <label>
            3X-UI面板版本号（选填）
            <input
              value={packageVersion}
              placeholder="留空安装最新版，例如 v3.3.0"
              onChange={(event) => setPackageVersion(event.target.value)}
              disabled={loading}
            />
          </label>
        )}
        {systemAction === "xui-domain" && (
          <label>
            域名
            <input value={domainInput} placeholder="panel.example.com"
              spellCheck={false} autoCapitalize="none" disabled={loading}
              onChange={(event) => setDomainInput(event.target.value)} />
          </label>
        )}
        {invalidDomain && domainInput.trim() && <p className="danger">请输入完整域名，例如 panel.example.com。</p>}
        {invalidVersion && <p className="danger">请输入类似 v3.3.0 的版本号。</p>}
        {err && <p className="danger">{err}</p>}
        <div className="actions">
          <button disabled={loading} onClick={() => close()}>
            取消
          </button>
          <button
            className={browserAction === "remove" || systemAction === "xui-remove" ? "danger" : "primary"}
            disabled={loading || !s.label || invalid || invalidVersion || invalidDomain || invalidAlias}
            onClick={next}
          >
            {loading
              ? "处理中…"
              : systemAction
                ? "验证并" + systemActions[systemAction]
              : browserAction
                ? "验证并" + browserActions[browserAction]
                : desktop
                  ? "验证并安装桌面"
                  : changePassword
                    ? "验证并设置密码"
                    : creating
                      ? userPassword
                        ? "创建、设置密码并部署"
                        : "仅用密钥创建并部署"
                      : existing
                        ? refreshManager
                          ? "验证并更新"
                          : "验证并升级"
                        : s.pin
                          ? "指纹一致，授权并部署"
                          : "读取主机指纹"}
          </button>
        </div>
      </section>
    </div>
  );
}
const catalog = {
  gh: "GitHub CLI",
  node: "Node.js LTS · npm",
  claude: "Claude Code CLI",
  cloudcli: "CloudCLI · Claude Code UI",
};
type Tool = keyof typeof catalog;
type SoftwareReport = { report: string; checkedAt: number };
type CloudCliForward = {
  state: "disconnected" | "recovering" | "connected";
  port: number | null;
  preferredPort: number | null;
  message?: string | null;
};
const readHardware = (id: string, liveOnly: boolean) =>
  call<string | null>(liveOnly ? "hardware-live" : "hardware-status", { site: { id } });
function Manage({ site, shared, back }: { site: Site; shared: boolean; back: () => void }) {
  const [text, update] = useState(""),
    [err, error] = useState(""),
    [loading, busy] = useState(false);
  const [report, setReport] = useState(""),
    [refreshDialog, showRefresh] = useState(false);
  const [passwordDialog, showPasswordDialog] = useState(false),
    [notice, setNotice] = useState("");
  const [webMessage, webNote] = useState("");
  const [forward, setForward] = useState<CloudCliForward>();
  const [forwardBusy, setForwardBusy] = useState(false);
  const webUrl = forward?.state === "connected" && forward.port
    ? `http://127.0.0.1:${forward.port}/` : "";
  const forwardRequested = !!forward && forward.state !== "disconnected";
  const [portEditor, setPortEditor] = useState<string>();
  const [claudeMessage, setClaudeMessage] = useState("");
  const [desktopDialog, showDesktop] = useState(false);
  const [browserDialog, showBrowser] = useState<BrowserAction>();
  const [systemDialog, showSystem] = useState<SystemAction>();
  const [panelInfo, setPanelInfo] = useState<PanelInfo>();
  const [panelExpanded, setPanelExpanded] = useState(false);
  const [panelCacheLoading, setPanelCacheLoading] = useState(false);
  const [checkedAt, setCheckedAt] = useState<number>();
  const [detecting, setDetecting] = useState(false);
  const [scanError, setScanError] = useState("");
  const [followTask, setFollowTask] = useState(false);
  const [codexUpgradeNote, setCodexUpgradeNote] = useState("");
  const [nodeVersionOpen, setNodeVersionOpen] = useState(false);
  const [nodeVersion, setNodeVersion] = useState("");
  const request = (action: string) => call<string>("manage", { site, action });
  async function saveCloudCliPort(value: string) {
    const text = value.trim();
    const port = text ? Number(text) : null;
    if (text && (!/^\d{1,5}$/.test(text) || !port || port > 65535)) {
      webNote("请输入 1 到 65535 之间的端口号。");
      return;
    }
    busy(true);
    try {
      await call("cloudcli-port", { site, local_port: port });
      setPortEditor(undefined);
      webNote(port ? `已保存首选端口 ${port}，下次打开时应用。` : "下次打开时会自动选择并记住端口。");
    } catch (e) {
      webNote(String(e));
    } finally {
      busy(false);
    }
  }
  const applyReport = ({ report, checkedAt }: SoftwareReport) => {
    update(report);
    setCheckedAt(checkedAt);
  };
  const scan = async (): Promise<SoftwareReport> =>
    demo
      ? { report: await request("status"), checkedAt: Date.now() / 1000 }
      : call<SoftwareReport>("manage", { site, action: "status" });
  async function detect() {
    setDetecting(true);
    setScanError("");
    try {
      applyReport(await scan());
    } catch (e) {
      setScanError(String(e));
    } finally {
      setDetecting(false);
    }
  }
  useEffect(() => {
    let done = false;
    setDetecting(true);
    async function initialScan() {
      if (!demo) {
        const cached = await call<SoftwareReport | null>("software-cache", {
          site,
        }).catch(() => null);
        if (cached && !done) applyReport(cached);
      }
      try {
        const result = await scan();
        if (!done) applyReport(result);
      } catch (e) {
        if (!done) setScanError(String(e));
      } finally {
        if (!done) setDetecting(false);
      }
    }
    void initialScan();
    return () => {
      done = true;
    };
  }, [site.id]);
  const logDivider = /^LOG\r?$/m.exec(text);
  const head = logDivider ? text.slice(0, logDivider.index) : text;
  const log = logDivider ? text.slice(logDivider.index + logDivider[0].length) : "";
  const lines = head.split(/\r?\n/),
    web = lines.includes("WEB_ON"),
    browserRunning = lines.includes("BROWSER_RUNNING") || lines.includes("FALKON_RUNNING"),
    systemRunning = lines.includes("SYSTEM_RUNNING"),
    lock =
      loading || detecting || followTask || lines.includes("BUSY") || browserRunning || systemRunning || !text;
  const hasActiveTask =
    followTask ||
    lines.includes("BUSY") ||
    browserRunning ||
    systemRunning ||
    lines.some((line) => line.startsWith("RDP running "));
  const canPollTasks = lines.includes("TASK_STATUS_V1");
  useEffect(() => {
    if (!hasActiveTask || detecting || demo) return;
    let cancelled = false;
    let timer: number;
    const activityLine =
      /^(BUSY$|WEB_ON$|RDP(?: |_)|JOB_FAILED\||(?:SYSTEM|BROWSER|FALKON)_RUNNING$|(?:BROWSER|FALKON)_LOG\|)/;
    async function pollTask() {
      try {
        if (canPollTasks) {
          const activity = await request("task-status");
          if (cancelled) return;
          update((previous) => {
            const snapshot = previous.split(/^LOG\r?$/m)[0];
            return (
              snapshot
                .split(/\r?\n/)
                .filter((line) => line && !activityLine.test(line))
                .join("\n") +
              "\n" +
              activity
            );
          });
          if (/^(BUSY$|RDP running |(?:SYSTEM|BROWSER|FALKON)_RUNNING$)/m.test(activity)) {
            setFollowTask(true);
            return;
          }
        }
        const result = await scan();
        if (!cancelled) {
          applyReport(result);
          setFollowTask(false);
          setScanError("");
        }
      } catch (e) {
        if (!cancelled) setScanError(String(e));
      } finally {
        if (!cancelled) timer = window.setTimeout(pollTask, 3000);
      }
    }
    timer = window.setTimeout(pollTask, 3000);
    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [hasActiveTask, canPollTasks, detecting, site.id]);
  const info = (k: Tool) =>
    lines.find((x) => x.startsWith("ITEM|" + k + "|"))?.split("|") || [];
  const softwareJobsReady = demo || lines.includes("SOFTWARE_JOBS_V2");
  const runtimeReady = demo || lines.includes("NODE_RUNTIME_V1");
  const cloudGlobalInstallReady = demo || lines.includes("CLOUDCLI_GLOBAL_INSTALL_V1");
  const codexReady = lines.includes("CODEX_ENTRY_V1");
  const codexSharedReady = lines.includes("CODEX_SHARED_V1");
  const codexNpmUpdateReady = demo || lines.includes("CODEX_NPM_UPDATE_V1");
  const codexEntry = lines.includes("CODEX_TERMINAL_ENTRY");
  const [, codexOrigin, codexTerminal, codexVersion] =
    lines.find((line) => line.startsWith("CODEX|"))?.split("|") || [];
  const runtimeRepair = !demo && !lines.includes("NODE_LIBATOMIC_V1") && log.includes("libatomic.so.1");
  const managedCloud = demo || lines.includes("CLOUD_RUNTIME_ACTIVE");
  const desktopReady = lines.includes("RDP_STATE ready");
  const chromeAvailable = lines.includes("CHROME_V1");
  const chromeVersion = lines
    .find((line) => line.startsWith("CHROME_VERSION|"))
    ?.slice("CHROME_VERSION|".length);
  const systemAvailable = lines.includes("SYSTEM_PACKAGES_V1");
  const xui = lines.find((line) => line.startsWith("XUI_INSTALLED|"));
  const xuiVersion = xui?.split("|")[1];
  const browserLog = lines
    .filter((line) => /^(?:BROWSER|FALKON)_LOG\|/.test(line))
    .map((line) => line.slice(line.indexOf("|") + 1))
    .join("\n");
  const taskLog = (browserRunning && browserLog.trim()) || log.trim() || browserLog.trim();
  const panelDomain =
    lines.find((line) => line.startsWith("XUI_DOMAIN|"))?.split("|")[1] ||
    /^域名 HTTPS 已启用 · ([a-z0-9.-]+) · 面板端口 [0-9]+\r?$/m.exec(log)?.[1];
  useEffect(() => {
    if (panelDomain) {
      setPanelInfo((current) => current && { ...current, domain: panelDomain });
    }
  }, [panelDomain]);
  async function togglePanelInfo() {
    if (panelExpanded || panelInfo) {
      setPanelExpanded(!panelExpanded);
      return;
    }
    setPanelCacheLoading(true);
    try {
      const info = await call<PanelInfo | null>("xui-info-cache", { site });
      if (info) {
        setPanelInfo(info);
        setPanelExpanded(true);
      } else {
        showSystem("xui-info");
      }
    } catch {
      showSystem("xui-info");
    } finally {
      setPanelCacheLoading(false);
    }
  }
  const desktopProgress = lines.find((x) => x.startsWith("RDP running "));
  const desktopError = lines.find((x) => x.startsWith("RDP failed "));
  const desktopAvailable = lines.includes("RDP_V1");
  const installed = (k: Tool) => !!info(k)[2] && info(k)[2] !== "missing";
  const cloudInstalled = installed("cloudcli");
  useEffect(() => {
    if (!cloudInstalled || forwardBusy) return;
    let cancelled = false;
    let timer: number;
    async function readForward() {
      try {
        const result = await call<CloudCliForward | null>("cloudcli-forward-status", { site });
        if (!cancelled && result) setForward(result);
      } catch {
        // Keep the last known state until the local status can be read again.
      } finally {
        if (!cancelled) timer = window.setTimeout(readForward, 2000);
      }
    }
    void readForward();
    return () => { cancelled = true; clearTimeout(timer); };
  }, [site.id, site.cloudcli_port, cloudInstalled, forwardBusy]);
  async function toggleCloudCli() {
    setForwardBusy(true);
    webNote("");
    try {
      const next = await call<CloudCliForward>(
        forwardRequested ? "cloudcli-disconnect" : "cloudcli-connect", { site },
      );
      setForward(next);
      if (!forwardRequested) await detect();
    } catch (err) {
      webNote(String(err));
    } finally {
      setForwardBusy(false);
    }
  }
  const managedNode = demo ? installed("node") : lines.includes("NODE_RUNTIME_ACTIVE");
  async function checkServerEnvironment(repair: boolean, managerUpdated = false) {
    const prefix = managerUpdated ? "云端管理脚本已更新。\n" : "";
    busy(true);
    setReport(prefix + "正在检测服务器环境…");
    try {
      const result = await scan();
      applyReport(result);
      const capabilities = result.report.split(/^LOG\r?$/m)[0].split(/\r?\n/);
      if (repair && (!capabilities.includes("ENV_REPAIR_V2") ||
        !capabilities.includes("XUI_PANEL_V1"))) {
        if (managerUpdated) {
          setReport("当前连接仍在使用旧版管理脚本，请重新建立反向隧道后再次检测。");
        } else {
          setReport("云端管理脚本需要更新。请验证普通账号后继续。");
          showRefresh(true);
        }
        return;
      }
      if (!capabilities.includes("ENV_V1")) {
        setReport("云端脚本暂不支持终端检测，请使用「检测并修复服务器环境」更新。");
        return;
      }
      const resultText = await request(repair ? "env-repair" : "env-check");
      setReport(prefix + resultText);
    } catch (e) {
      setReport(prefix + "服务器环境检测或修复失败：" + String(e));
    } finally {
      busy(false);
    }
  }
  function requestCodexUpgrade() {
    setCodexUpgradeNote("");
    if (!codexNpmUpdateReady) {
      void checkServerEnvironment(true);
    } else {
      void run("update", ["codex"]);
    }
  }
  async function run(action: string, tools: (Tool | "codex")[] = [], argument?: string) {
    const codexUpgrade = action === "update" && tools[0] === "codex";
    if (action === "update" && tools.includes("cloudcli") && !cloudGlobalInstallReady) {
      void checkServerEnvironment(true);
      return;
    }
    if (!runtimeReady && action !== "remove" && tools.some((tool) => tool === "node" || tool === "cloudcli")) {
      void checkServerEnvironment(true);
      return;
    }
    if (
      action === "install" &&
      tools.includes("cloudcli") &&
      !managedNode &&
      !tools.includes("node")
    ) {
      if (!confirm("是否先在当前账号目录安装专用 Node.js 26.x LTS，再安装 CloudCLI？"))
        return;
      tools = ["node", ...tools];
    }
    if ((action === "migrate" || action === "update") && tools.includes("cloudcli") && !managedNode) {
      error("请先安装专用 Node.js 或选择版本，然后再迁移或更新 CloudCLI。");
      return;
    }
    if (
      ["restart", "stop", "remove"].includes(action) &&
      !confirm(
        action === "remove"
          ? tools[0] === "codex"
            ? "移除 Bash 的 Codex CLI 入口？CloudCLI 网页仍可使用 Codex，登录和配置会保留。"
            : "卸载 " + catalog[tools[0]] + "？将保留配置和项目，可能中断会话。"
          : "此操作可能中断当前会话，继续？",
      )
    )
      return;
    if (tools.length && !softwareJobsReady) return;
    busy(true);
    error("");
    if (codexUpgrade) setCodexUpgradeNote("正在提交 Codex CLI 升级任务…");
    try {
      if (action === "restart" || action === "stop") {
        webNote(action === "stop" ? "正在停止服务器端 CloudCLI…" : "正在重启服务器端 CloudCLI…");
      }
      const v = await request(tools.length
        ? "job " + action + " " + tools.join(" ") + (argument ? " " + argument : "")
        : action);
      if (action === "claude-repair") setClaudeMessage(v);
      if (action === "restart" || action === "stop") webNote("");
      if (codexUpgrade) setCodexUpgradeNote("已提交 Codex CLI 升级任务，进度见下方任务日志。");
      if (tools.length && !demo) setFollowTask(true);
      else await detect();
    } catch (e) {
      if (codexUpgrade) setCodexUpgradeNote("Codex CLI 升级任务提交失败。");
      if (["start", "stop", "restart"].includes(action))
        webNote(String(e) || "启动请求未完成");
      error(String(e));
    } finally {
      busy(false);
    }
  }
  return (
    <>
      <button onClick={back}>
        <ArrowLeft />
        连接总览
      </button>
      <header>
        <div>
          <h1>管理 {site.label}</h1>
          <p>
            {site.user}@{site.host} · 普通用户
          </p>
        </div>
      </header>
      {err && <div className="warning">{err}</div>}
      <ServerHardware
        siteId={site.id}
        shared={shared}
        read={readHardware}
      />
      {!demo && (
        <section>
          <header>
            <h2>普通用户账号</h2>
            <button
              disabled={loading || lines.includes("BUSY")}
              onClick={() => {
                setNotice("");
                showPasswordDialog(true);
              }}
            >
              设置 / 修改密码
            </button>
          </header>
          <p>{site.user} · 专用密钥连接。修改密码不影响密钥回连。</p>
          {notice && <div role="status">{notice}</div>}
        </section>
      )}
      {browserDialog && (
        <Pair
          existing={site}
          name={site.label}
          browserAction={browserDialog}
          close={(message) => {
            showBrowser(undefined);
            if (message) {
              setNotice(message);
              setFollowTask(true);
            }
          }}
        />
      )}
      {systemDialog && (
        <Pair
          existing={site}
          name={site.label}
          systemAction={systemDialog}
          onPanelInfo={(info) => {
            setPanelInfo(info);
            setPanelExpanded(true);
          }}
          close={(message) => {
            showSystem(undefined);
            if (message) {
              if (systemDialog === "xui-remove") {
                setPanelExpanded(false);
                setPanelInfo(undefined);
              }
              setFollowTask(true);
            }
          }}
        />
      )}
      {desktopDialog && (
        <Pair
          existing={site}
          name={site.label}
          desktop
          close={(message) => {
            showDesktop(false);
            if (message) {
              setNotice(message);
              setFollowTask(true);
            }
          }}
        />
      )}
      {passwordDialog && (
        <Pair
          existing={site}
          name={site.label}
          changePassword
          close={(message) => {
            showPasswordDialog(false);
            setNotice(message || "");
          }}
        />
      )}
      {refreshDialog && (
        <Pair
          name={site.label}
          existing={site}
          refreshManager
          refreshAsUser
          close={(message) => {
            showRefresh(false);
            if (message) {
              void checkServerEnvironment(true, true);
            } else {
              setReport("已取消验证，云端脚本和 PATH 未改动。");
            }
          }}
        />
      )}
      {!demo && (
        <section>
          <h2>服务器环境</h2>
          <p>检查 Bash 和非交互 SSH 的命令路径。需要时会更新云端脚本，并备份后修复 PATH。</p>
          <div className="actions">
            <button disabled={loading || detecting || hasActiveTask} onClick={() => void checkServerEnvironment(false)}>
              仅检测
            </button>
            <button disabled={loading || detecting || hasActiveTask} onClick={() => void checkServerEnvironment(true)}>
              检测并修复服务器环境
            </button>
            <button
              disabled={lock || hasActiveTask || !systemAvailable}
              onClick={() => showSystem("ubuntu-update")}
            >
              更新软件（Ubuntu）
            </button>
          </div>
          {text && !systemAvailable && <p>请先检测并修复服务器环境，以启用系统更新和 3X-UI面板管理。</p>}
          {report && <pre role="status">{report}</pre>}
        </section>
      )}
      <section>
        <h2>
          <Box />
          软件目录
        </h2>
        {(!runtimeReady || runtimeRepair) && text && (
          <p className="warning">
            {runtimeRepair
              ? "此服务器缺少 libatomic.so.1。请先使用「检测并修复服务器环境」，然后重试安装 Node.js。"
              : "更新此服务器的管理脚本后，即可使用专用 Node.js 和版本选择。"}

          </p>
        )}
        {nodeVersionOpen && (
          <div className="overlay">
            <section role="dialog" aria-modal="true" aria-label="指定 Node.js 版本">
              <h2>指定 Node.js 版本</h2>
              <p>输入 Node.js 官网发布的完整版本号。已安装的 CloudCLI 会在新运行时验证通过后切换。</p>
              <form onSubmit={(event) => {
                event.preventDefault();
                const version = nodeVersion.trim().replace(/^v/, "");
                if (!/^\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(version)) return;
                setNodeVersionOpen(false);
                void run("select", ["node"], "v" + version);
              }}>
                <label>版本号
                  <input autoFocus value={nodeVersion} placeholder="26.15.1"
                    onChange={(event) => setNodeVersion(event.target.value)} />
                </label>
                <div className="actions">
                  <button type="button" onClick={() => setNodeVersionOpen(false)}>取消</button>
                  <button className="primary" type="submit" disabled={lock || !/^v?\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(nodeVersion.trim())}>安装并切换</button>
                </div>
              </form>
            </section>
          </div>
        )}
        <div className="actions">
          <button
            disabled={detecting || loading || hasActiveTask}
            onClick={() => void detect()}
          >
            检测安装信息
          </button>

          <small>
            {detecting
              ? "正在检测…"
              : checkedAt
                ? "上次检测 " + new Date(checkedAt * 1000).toLocaleString()
                : "暂无检测记录"}
          </small>
        </div>

        {scanError && (
          <p className="warning">
            检测失败 {scanError}
            {checkedAt ? " · 显示上次检测记录" : ""}
          </p>
        )}
        {text && !demo && !canPollTasks && (
          <div className="warning">
            更新云端管理脚本后，已建立的反向隧道可复用同一条 SSH
            会话，任务期间可单独读取日志。

          </div>
        )}
        {!demo && (
          <article>
            <div className="flex items-center gap-3">
              <div className="grow software-label" data-installed={desktopAvailable ? desktopReady : undefined}>
                <strong>Ubuntu 22.04 桌面 · Xfce + xrdp</strong>
                <p>
                  {!text
                    ? "查询中…"
                    : !desktopAvailable
                      ? "请先更新管理脚本以读取桌面状态"
                      : desktopProgress
                        ? "安装中 · " + desktopProgress.slice(12)
                        : desktopError
                          ? "未就绪 · " + desktopError.slice(11)
                          : desktopReady
                            ? "已安装 · 服务器正在监听 TCP 3389"
                            : "未安装 · TCP 3389"}
                </p>
              </div>

              {!desktopReady && (
                <button
                  disabled={lock || hasActiveTask || !desktopAvailable}
                  onClick={() => showDesktop(true)}
                >
                  安装
                </button>
              )}
              {desktopReady && (
                <button
                  onClick={async () => {
                    try {
                      await navigator.clipboard.writeText(site.host + ":3389");
                      setNotice("已复制远程桌面地址");
                    } catch {
                      setNotice("请手动复制远程桌面地址");
                    }
                  }}
                >
                  复制地址
                </button>
              )}
            </div>
            {desktopReady ? (
              <p>
                Windows 按 Win + R，输入 mstsc，连接 {site.host}:3389。选择
                Xorg，使用 {site.user}{" "}
                的系统密码登录。云安全组和防火墙需允许你的公网 IP 访问 TCP
                3389。
              </p>
            ) : (
              <p>
                安装需要验证管理员身份。安装后使用 Windows
                远程桌面登录。
              </p>
            )}
            {lines.includes("RDP_PASSWORD") && (
              <p>
                请在上方「设置 / 修改密码」为 {site.user} 设置桌面登录密码。
              </p>
            )}
            {desktopError && (
              <p>
                管理员可查看安装日志{" "}
                <code>journalctl -u stone-bridge-rdp -n 50</code>
              </p>
            )}
          </article>
        )}
        {!demo && (
          <article>
            <div className="flex items-center gap-3">
              <div className="grow software-label" data-installed={chromeAvailable ? !!chromeVersion : undefined}>
                <strong>Google Chrome</strong>
                <p>
                  {!text
                    ? "查询中…"
                    : !chromeAvailable
                      ? "请先更新管理脚本"
                      : browserRunning
                        ? "正在处理软件包…"
                        : chromeVersion
                          ? "已安装 · " + chromeVersion
                          : "未安装"}
                </p>
              </div>

              {!chromeVersion && (
                <button disabled={lock || hasActiveTask || !chromeAvailable} onClick={() => showBrowser("install")}>
                  安装
                </button>
              )}
              {chromeAvailable && chromeVersion && (
                <button disabled={lock || browserRunning} onClick={() => showBrowser("update")}>
                  更新
                </button>
              )}
              {chromeAvailable && chromeVersion && (
                <button disabled={lock || browserRunning} onClick={() => showBrowser("remove")}>
                  卸载
                </button>
              )}
            </div>
            <p>安装后在 Ubuntu 远程桌面的应用菜单打开 Google Chrome。</p>
          </article>
        )}
        {(Object.keys(catalog) as Tool[]).map((k) => {
          const [, , source, login, version] = info(k),
            has = installed(k),
            manageable = source === "managed" || source === "legacy",
            failedAction = lines
              .find((x) => x.startsWith("JOB_FAILED|" + k + "|"))
              ?.split("|")[2];
          return (
            <article key={k}>
              <div className="flex items-center gap-3">
                <div className="grow software-label" data-installed={source ? has : undefined}>
                  <strong>{catalog[k]}</strong>
                  <p>
                    {!source
                      ? "查询中…"
                      : has
                        ? (source === "managed"
                            ? "已安装"
                            : source === "legacy"
                              ? "已识别旧目录安装"
                              : "已有安装") +
                          " · " +
                          (version || "版本未识别")
                        : "未安装"}{" "}
                    {login === "yes"
                      ? " · 已登录"
                      : login === "check"
                        ? " · 请检查登录"
                        : login === "browser"
                          ? " · 网页登录"
                          : ""}
                  </p>
                </div>
                {!has && (
                  <button
                    disabled={lock || hasActiveTask || !source || !softwareJobsReady}
                    onClick={() => void run("install", [k])}
                  >
                    安装
                  </button>
                )}
                {failedAction && (has || failedAction !== "install") && (
                  <button
                    className="danger"
                    disabled={
                      lock ||
                      (failedAction === "remove" &&
                        k === "node" &&
                        installed("cloudcli"))
                    }
                    onClick={() => failedAction === "select" ? setNodeVersionOpen(true) : run(failedAction, [k])}
                  >
                    失败 · 重试
                  </button>
                )}
                {manageable && (
                  <>
                    {(k !== "node" || managedNode) && (k !== "cloudcli" || managedCloud) && (
                      <button
                        disabled={lock || !softwareJobsReady}
                        onClick={() => run("update", [k])}
                      >
                        {k === "node" ? "升级 Node.js" : k === "cloudcli" ? "升级 CloudCLI" : "更新"}
                      </button>
                    )}
                    <button
                      disabled={
                        lock ||
                        !softwareJobsReady ||
                        (k === "node" && installed("cloudcli"))
                      }
                      onClick={() => run("remove", [k])}
                    >
                      卸载
                    </button>
                  </>
                )}
              </div>
              {source === "existing" && softwareJobsReady && (
                <p>此版本由外部安装方式管理，请使用原安装方式更新或卸载。</p>
              )}
              {k === "node" && runtimeReady && !demo && (
                <div className="actions">
                  {!managedNode && has && (
                    <button disabled={lock} onClick={() => run("update", ["node"])}>
                      安装专用 Node.js 26.x LTS
                    </button>
                  )}
                  <button disabled={lock} onClick={() => setNodeVersionOpen(true)}>
                    指定 Node.js 版本
                  </button>
                  {managedNode && <small>当前账号的专用运行时</small>}
                </div>
              )}
              {k === "node" && installed("cloudcli") && (
                <p>CloudCLI 依赖 Node.js，暂不能卸载。</p>
              )}
              {k === "claude" && has && (
                <>
                  {!demo && !lines.includes("CLAUDE_V1") && (
                    <div className="warning">
                      Claude
                      使用了隔离的旧安装目录。请先更新云端管理脚本，再修复为当前用户的原生安装。

                    </div>
                  )}
                  <div className="actions">
                    <button
                      disabled={lock || (!demo && !lines.includes("CLAUDE_V1"))}
                      onClick={() => {
                        setClaudeMessage("");
                        run("claude-repair");
                      }}
                    >
                      修复 Claude 安装
                    </button>
                  </div>
                  {claudeMessage && <pre>{claudeMessage}</pre>}
                </>
              )}
              {k === "cloudcli" && has && (
                <>
                  {runtimeReady && manageable && !managedCloud && (
                    <button disabled={lock || !managedNode || web}
                      onClick={() => run("migrate", ["cloudcli"])}>
                      切换到专用 Node.js
                    </button>
                  )}
                  {!demo && !lines.includes("WEB_V2") && (
                    <div className="warning">
                      旧版管理脚本使用了 CloudCLI
                      不支持的启动参数。请先更新脚本，保留软件和回连配置。

                    </div>
                  )}
                  <div className="actions">
                    <b>服务器端 · {web || webUrl ? "运行中" : "未启动"}</b>
                    <span role="status">
                      本地 SSH 映射 · {forwardBusy ? "处理中…" : !forward ? "检测中…" :
                        webUrl ? "已连接" : forwardRequested ? "正在恢复映射" : "未连接"}
                    </span>
                    <button
                      disabled={forwardBusy || !forward ||
                        (!forwardRequested && (lock || (!demo && !lines.includes("WEB_V2"))))}
                      onClick={() => void toggleCloudCli()}
                    >
                      {forwardRequested ? "断开 CloudCLI" : "连接 CloudCLI"}
                    </button>
                    <button disabled={loading} onClick={() => setPortEditor(String(site.cloudcli_port ?? ""))}>
                      设置本地端口
                    </button>
                    <small>{site.cloudcli_port ? `首选端口 ${site.cloudcli_port}` : "首次连接时自动分配端口"}</small>
                    {web && (
                      <>
                        <button
                          disabled={
                            lock || (!demo && !lines.includes("WEB_V2"))
                          }
                          onClick={() => run("restart")}
                        >
                          重启服务器端
                        </button>
                        <button disabled={lock} onClick={() => run("stop")}>
                          停止服务器端
                        </button>
                      </>
                    )}
                  </div>
                  {portEditor !== undefined && (
                    <form className="actions" onSubmit={(event) => {
                      event.preventDefault();
                      void saveCloudCliPort(portEditor);
                    }}>
                      <label>首选本地端口
                        <input inputMode="numeric" value={portEditor} onChange={(event) => setPortEditor(event.target.value)} />
                      </label>
                      <button type="submit" disabled={loading}>保存端口</button>
                      <button type="button" disabled={loading} onClick={() => setPortEditor(undefined)}>取消</button>
                      <small>留空则在下次手动连接时重新分配。</small>
                    </form>
                  )}
                  {webMessage && <p role="status">{webMessage}</p>}
                  {forwardRequested && !webUrl && forward?.message && <p role="status">{forward.message}</p>}
                  {webUrl && (
                    <div className="code">
                      <a className="underline" href={webUrl} onClick={(event) => {
                        event.preventDefault();
                        if (!demo) void openUrl(webUrl).catch((err) => webNote(String(err)));
                      }}>{webUrl}</a>
                      <button
                        onClick={() =>
                          navigator.clipboard
                            .writeText(webUrl)
                            .then(() => webNote("本机地址已复制"))
                            .catch(() => webNote("请手动复制地址"))
                        }
                      >
                        复制地址
                      </button>
                    </div>
                  )}
                </>
              )}
            </article>
          );
        })}
        {installed("node") && installed("cloudcli") && (
          <article>
            <div className="flex items-center gap-3">
              <div className="grow software-label"
                data-installed={codexReady && codexOrigin ? codexOrigin !== "none" : undefined}>
                <strong>Codex CLI</strong>
                <p>
                  {!codexReady
                      ? "更新管理脚本后可检测 Codex CLI。"
                      : codexOrigin === "none"
                        ? "未检测到可运行的 Codex CLI"
                        : [
                            codexVersion ? "版本 " + codexVersion : "版本读取失败",
                            codexOrigin === "legacy" || codexOrigin === "managed" ? "旧版独立入口" :
                              codexOrigin === "independent" ? "外部安装" : "CloudCLI 自带",
                            codexTerminal === "yes" ? "Bash 终端可用" : "Bash 终端不可用",
                          ].join(" · ")}
                </p>
              </div>

              {codexSharedReady && codexOrigin !== "independent" &&
                (codexOrigin === "legacy" || codexTerminal !== "yes") && (
                <button disabled={lock} onClick={() => void run("expose", ["codex"])}>
                  {codexOrigin === "legacy" ? "切换到共享版" : "补建入口"}
                </button>
              )}
              {codexSharedReady && managedCloud && (
                <button
                  disabled={lock || !softwareJobsReady}
                  onClick={requestCodexUpgrade}
                >
                  单独升级 Codex CLI
                </button>
              )}
              {codexSharedReady && codexEntry && (
                <button disabled={lock} onClick={() => void run("remove", ["codex"])}>
                  卸载 Bash 入口
                </button>
              )}
            </div>
            {codexSharedReady && (
              <p>
                {!managedCloud ? "请先在 CloudCLI 一栏切换到专用 Node.js。"
                  : "只通过 npm 更新共用的 Codex CLI，CloudCLI 可继续运行。"}
              </p>
            )}
            {codexOrigin === "independent" && (
              <p>请用原安装方式升级此版本。</p>
            )}
            {codexUpgradeNote && <p role="status">{codexUpgradeNote}</p>}
          </article>
        )}
        {!demo && (
          <article>
            <div className="flex items-center gap-3">
              <div className="grow software-label" data-installed={systemAvailable ? !!xui : undefined}>
                <strong>3X-UI面板</strong>
                <p>{!text ? "查询中…" : !systemAvailable ? "请先更新管理脚本" :
                  xui ? "已安装" + (xuiVersion ? " · " + xuiVersion : "") : "未安装"}</p>
              </div>
              <button aria-expanded={panelExpanded}
                disabled={!xui || panelCacheLoading || (!panelExpanded && lock)}
                onClick={() => void togglePanelInfo()}>
                连接信息 {panelExpanded ? "▴" : "▾"}
              </button>
              <button disabled={!xui || lock || hasActiveTask} onClick={() => showSystem("xui-domain")}>
                设置域名
              </button>
              <button
                className={xui ? "danger" : undefined}
                disabled={lock || hasActiveTask || !systemAvailable}
                onClick={() => showSystem(xui ? "xui-remove" : "xui-install")}
              >
                {xui ? "卸载" : "安装"}
              </button>
            </div>
            {xui && panelExpanded && panelInfo && (
              <>
                <PanelConnection info={panelInfo} domain={panelDomain} />
                <button className="mt-3" disabled={lock || hasActiveTask}
                  onClick={() => showSystem("xui-info")}>
                  刷新连接信息
                </button>
              </>
            )}
          </article>
        )}
      </section>
      <section>
        <h2>
          <SquareTerminal />
          任务日志 {hasActiveTask ? "· 执行中" : ""}
        </h2>
        <pre>{taskLog || "暂无任务"}</pre>
      </section>
    </>
  );
}
createRoot(document.getElementById("root")!).render(<App />);
