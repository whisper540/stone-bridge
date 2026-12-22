import { useCallback, useEffect, useRef, useState } from "react";
import { Cpu, RefreshCw } from "lucide-react";

function parseHardware(report: string) {
  const [format, ...lines] = report.trimEnd().split(/\r?\n/);
  if (format !== "HARDWARE_STATUS_V1") throw Error("服务器返回的资源信息格式无效");
  const entries = lines.map((line) => line.split("\t"));
  const [, host, system] = entries.find(([key]) => key === "HOST") ?? [];
  const [, model, arch, cpus] = entries.find(([key]) => key === "CPU") ?? [];
  const [, usage] = entries.find(([key]) => key === "CPU_USAGE") ?? [];
  const [, memoryTotal, memoryAvailable] = entries.find(([key]) => key === "MEMORY") ?? [];
  const total = Number(memoryTotal);
  const available = Number(memoryAvailable);
  const memory = total > 0 && available >= 0 && available <= total ? { total, available } : null;
  const disks = entries.flatMap(([key, total, used, available, source, mount]) => {
    if (key !== "DISK" || !mount || !(Number(total) > 0)) return [];
    return [{ mount, source, total: Number(total), used: Number(used), available: Number(available) }];
  });
  disks.sort((a, b) => Number(b.mount === "/") - Number(a.mount === "/"));
  return { host, system, model, arch, cpus, cpuUsage: Number(usage), memory, disks };
}

function capacity(kib: number) {
  const units = ["KiB", "MiB", "GiB", "TiB", "PiB"];
  let index = 0;
  while (kib >= 1024 && index < units.length - 1) {
    kib /= 1024;
    index++;
  }
  return `${kib.toLocaleString(undefined, { maximumFractionDigits: 1 })} ${units[index]}`;
}

function Usage({ label, value }: { label: string; value: number }) {
  if (!Number.isFinite(value)) return <p>占用数据暂不可用</p>;
  return (
    <>
      <strong>{value.toFixed(1)}%</strong>
      <progress aria-label={label} value={Math.min(100, value)} max={100} />
    </>
  );
}

type Snapshot = { data: ReturnType<typeof parseHardware>; time: Date };
type Reading = { snapshot?: Snapshot; error: string };
type ReadHardware = (siteId: string, liveOnly: boolean) => Promise<string | null>;
const samples = new Map<string, Promise<Reading>>();

function sampleHardware(siteId: string, read: ReadHardware, refresh: boolean, liveOnly: boolean) {
  const previous = samples.get(siteId);
  if (previous && !refresh) return previous;
  const latest = read(siteId, liveOnly)
    .then(async (report) => {
      if (report === null) return (await previous) ?? { error: "" };
      return { snapshot: { data: parseHardware(report), time: new Date() }, error: "" };
    })
    .catch(async (err) => ({ snapshot: (await previous)?.snapshot, error: String(err) }));
  samples.set(siteId, latest);
  return latest;
}

export function ServerHardware({
  siteId, shared, read, updateManager,
}: {
  siteId: string;
  shared: boolean;
  read: ReadHardware;
  updateManager: () => void;
}) {
  const [reading, setReading] = useState<Reading>();
  const [loading, setLoading] = useState(true);
  const active = useRef(false);
  const inFlight = useRef(false);
  const load = useCallback(async (refresh: boolean, liveOnly = false) => {
    if (inFlight.current) return;
    inFlight.current = true;
    setLoading(true);
    try {
      const latest = await sampleHardware(siteId, read, refresh, liveOnly);
      if (active.current) setReading(latest);
    } finally {
      inFlight.current = false;
      if (active.current) setLoading(false);
    }
  }, [read, siteId]);
  useEffect(() => {
    active.current = true;
    void load(false);
    return () => { active.current = false; };
  }, [load]);

  const { snapshot, error } = reading ?? {};
  const data = snapshot?.data;
  const needsUpdate = error === "HARDWARE_MANAGER_UPDATE_REQUIRED";
  const autoRefresh = shared && !needsUpdate;
  useEffect(() => {
    if (!autoRefresh) return;
    const timer = window.setInterval(() => void load(true, true), 60_000);
    return () => window.clearInterval(timer);
  }, [autoRefresh, load]);

  return (
    <section>
      <header>
        <h2><Cpu />服务器硬件与资源</h2>
        <button disabled={loading} onClick={() => void load(true)}>
          <RefreshCw /> 刷新资源
        </button>
      </header>
      <p role="status">
        {[
          snapshot && `采样时间 ${snapshot.time.toLocaleString()}`,
          loading && "正在采样…",
          autoRefresh && "每 1 分钟自动刷新",
        ].filter(Boolean).join(" · ")}
      </p>
      {needsUpdate ? (
        <div className="warning">
          <p>请更新管理脚本。若隧道在更新前已连接，请先重新建立隧道，再点击「刷新资源」。</p>
          <button onClick={updateManager}>用普通账号更新管理脚本</button>
        </div>
      ) : error && (
        <p className="warning" role="alert">
          读取资源信息失败 {error}{snapshot ? " · 显示上次采样" : ""}
        </p>
      )}
      {data && (
        <>
          <p>{[data.host, data.system].filter(Boolean).join(" · ")}</p>
          <div className="server-resource-grid">
            <div className="server-resource">
              <h3>CPU</h3>
              <p>{data.model || "型号未知"}</p>
              <p>{[data.arch, data.cpus && `${data.cpus} 个逻辑 CPU`].filter(Boolean).join(" · ")}</p>
              <Usage label="CPU 占用" value={data.cpuUsage} />
            </div>
            <div className="server-resource">
              <h3>内存</h3>
              {data.memory ? (
                <>
                  <p>总量 {capacity(data.memory.total)} · 可用 {capacity(data.memory.available)}</p>
                  <Usage label="内存占用" value={100 * (1 - data.memory.available / data.memory.total)} />
                </>
              ) : <p>内存数据暂不可用</p>}
            </div>
            {data.disks.map((disk) => (
              <div className="server-resource" key={disk.mount}>
                <h3>磁盘 {disk.mount}</h3>
                <p>{disk.source}</p>
                <p>总量 {capacity(disk.total)} · 已用 {capacity(disk.used)} · 可用 {capacity(disk.available)}</p>
                <Usage label={`磁盘 ${disk.mount} 占用`} value={100 * disk.used / disk.total} />
              </div>
            ))}
            {!data.disks.length && <p>磁盘数据暂不可用</p>}
          </div>
        </>
      )}
    </section>
  );
}
