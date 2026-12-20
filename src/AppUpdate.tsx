import { useEffect, useState } from "react";
import { Channel, invoke } from "@tauri-apps/api/core";
import { getVersion } from "@tauri-apps/api/app";

type UpdateStatus = {
  current: string;
  latest: string | null;
  needsInstallation: boolean;
  portable: boolean;
  portableError: string | null;
};

type Progress =
  | { stage: "downloading"; received: number; total: number | null }
  | { stage: "installing" };

export function AppUpdate() {
  const [version, setVersion] = useState("");
  const [status, setStatus] = useState<UpdateStatus>();
  const [checking, setChecking] = useState(true);
  const [progress, setProgress] = useState<Progress>();
  const [error, setError] = useState("");

  async function check() {
    setChecking(true);
    setError("");
    try {
      const result = await invoke<UpdateStatus>("check_for_update");
      setStatus(result);
      setVersion(result.current);
    } catch {
      setError("无法检查更新，请稍后重试。");
    } finally {
      setChecking(false);
    }
  }

  useEffect(() => {
    void getVersion().then(setVersion).catch(() => {});
    void check();
  }, []);

  async function install() {
    setError("");
    setProgress({ stage: "downloading", received: 0, total: null });
    const channel = new Channel<Progress>(setProgress);
    try {
      await invoke("install_update", { progress: channel });
    } catch (err) {
      setError(`升级失败，可以再试一次。 ${String(err)}`);
      setProgress(undefined);
    }
  }

  const percent =
    progress?.stage === "downloading" && progress.total
      ? Math.min(100, Math.floor((progress.received / progress.total) * 100))
      : undefined;
  return (
    <div className={status?.latest ? "update-notice has-update" : "update-notice"}>
      <div aria-live="polite">
        <strong>
          {status?.latest
            ? `发现新版本 v${status.latest}`
            : `stone-bridge${version ? ` v${version}` : ""}`}
        </strong>
        {checking && <small>正在检查更新…</small>}
        {!checking && !error && status?.latest === null && <small>已是最新版本</small>}
        {status?.latest && (
          <small>
            {status.needsInstallation
              ? "免安装版将打开安装程序，已有服务器配置会保留。"
              : status.portable
                ? "将在当前目录升级并重启，已连接的反向隧道会断开。"
                : "升级时应用会重启，已连接的反向隧道会断开。"}
          </small>
        )}
        {progress?.stage === "downloading" && (
          <small>正在下载{percent === undefined ? "…" : ` ${percent}%`}</small>
        )}
        {progress?.stage === "installing" && <small>正在校验并安装…</small>}
        {error && <small role="alert">{error}</small>}
        {!error && !progress && status?.portableError && <small role="alert">{status.portableError}</small>}
      </div>
      {status?.latest ? (
        <button className="primary" disabled={!!progress} onClick={install}>
          {progress ? "正在升级…" : error ? "重试升级" : "立即升级"}
        </button>
      ) : (
        <button disabled={checking} onClick={check}>检查更新</button>
      )}
    </div>
  );
}
