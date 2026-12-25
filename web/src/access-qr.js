export const ACCESS_QR_REFRESH_MS = 30000;

/**
 * Picks the phone-reachable origin for the QR code from /api/access-info.
 * Keeps a manually chosen candidate IP while it is still present on the machine.
 * Never falls back to loopback (127.0.0.1), which is unreachable from a phone.
 */
export function pickAccessUrl(info, preferredIp = "") {
  const list = Array.isArray(info?.candidates) ? info.candidates : [];
  if (preferredIp) {
    const match = list.find((item) => item && item.ip === preferredIp && typeof item.url === "string" && item.url);
    if (match) return { url: match.url, ip: match.ip };
  }
  if (typeof info?.url === "string" && /^https?:\/\//i.test(info.url)) {
    const first = list[0];
    return { url: info.url, ip: first && typeof first.ip === "string" ? first.ip : "" };
  }
  return { url: "", ip: "" };
}

export function formatAccessCandidateLabel(item) {
  const label = item?.label || "局域网";
  const ip = item?.ip || "";
  return `${label} · ${ip}`;
}

export function accessCountdownSeconds(nextRefreshAt, nowMs = Date.now()) {
  const remaining = Number(nextRefreshAt) - Number(nowMs);
  if (!Number.isFinite(remaining) || remaining <= 0) return 0;
  return Math.ceil(remaining / 1000);
}

export function formatAccessClock(ts) {
  const date = new Date(ts);
  if (Number.isNaN(date.getTime())) return "";
  const pad = (n) => String(n).padStart(2, "0");
  return `${pad(date.getHours())}:${pad(date.getMinutes())}:${pad(date.getSeconds())}`;
}
