import http from "node:http";
import net from "node:net";
import os from "node:os";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, "..", "..");
const webRoot = path.join(rootDir, "mobile", "unpackage", "dist", "build", "web");
const shellFile = path.join(__dirname, "shell.html");
const PORT = Number(process.env.TASKFLOW_PREVIEW_PORT || 8093);
const BACKEND_PORT = 8082;
const BACKEND_HOST = "127.0.0.1";
const DEMO_USERNAME = process.env.TASKFLOW_PREVIEW_DEMO_USER || "demo_c677d4";
const DEMO_PASSWORD = process.env.TASKFLOW_PREVIEW_DEMO_PASS || "Demo@12345";

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "application/javascript; charset=utf-8",
  ".mjs": "application/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".svg": "image/svg+xml",
  ".ico": "image/x-icon",
  ".webp": "image/webp",
  ".woff": "font/woff",
  ".woff2": "font/woff2",
  ".ttf": "font/ttf",
  ".mp4": "video/mp4",
};

function send(res, status, body, headers = {}) {
  res.writeHead(status, { "Cache-Control": "no-store", ...headers });
  res.end(body);
}

function isPrivateIPv4Host(hostname) {
  const m = /^(\d+)\.(\d+)\.(\d+)\.(\d+)$/.exec(hostname || "");
  if (!m) return false;
  const [a, b, , d] = m.slice(1).map(Number);
  if (a < 0 || a > 255 || b < 0 || b > 255 || d < 0 || d > 255) return false;
  if (a === 10) return true;
  if (a === 192 && b === 168) return true;
  if (a === 172 && b >= 16 && b <= 31) return true;
  return false;
}

function preferredLanHost() {
  const nets = os.networkInterfaces();
  const candidates = [];
  for (const name of Object.keys(nets)) {
    for (const ni of nets[name] || []) {
      if (ni.family !== "IPv4" || ni.internal) continue;
      if (!isPrivateIPv4Host(ni.address)) continue;
      if (ni.address.startsWith("192.168.137.")) continue; // hotspot gateway last resort
      candidates.push(ni.address);
    }
  }
  candidates.sort((x, y) => (x.startsWith("10.") ? 0 : 1) - (y.startsWith("10.") ? 0 : 1));
  return candidates[0] || "10.121.194.80";
}

let cachedDemoToken = "";
let tokenFetchingPromise = null;

async function fetchFreshDemoToken() {
  const r = await fetch(`http://${BACKEND_HOST}:${BACKEND_PORT}/api/auth/login`, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ username: DEMO_USERNAME, password: DEMO_PASSWORD, rememberMe: true }),
  });
  const j = await r.json();
  if (!r.ok || j.code !== "OK" || !j.data?.token) {
    throw new Error(`demo login failed: HTTP ${r.status} ${j.code || ""}`);
  }
  cachedDemoToken = j.data.token;
  return cachedDemoToken;
}

async function getValidDemoToken(forceRefresh = false) {
  if (forceRefresh) {
    if (!tokenFetchingPromise) {
      tokenFetchingPromise = fetchFreshDemoToken().finally(() => { tokenFetchingPromise = null; });
    }
    return tokenFetchingPromise;
  }
  if (cachedDemoToken) {
    try {
      const r = await fetch(`http://${BACKEND_HOST}:${BACKEND_PORT}/api/users/me`, {
        headers: { Authorization: `Bearer ${cachedDemoToken}` },
      });
      if (r.ok) return cachedDemoToken;
    } catch {}
  }
  if (!tokenFetchingPromise) {
    tokenFetchingPromise = fetchFreshDemoToken().finally(() => { tokenFetchingPromise = null; });
  }
  return tokenFetchingPromise;
}

async function serveIndexHtml(res, urlObj) {
  const filePath = path.join(webRoot, "index.html");
  const html = fs.readFileSync(filePath, "utf8");
  const isLoginMode = urlObj.searchParams.get("mode") === "login";
  let sessionJs = "";
  if (isLoginMode) {
    sessionJs = `localStorage.removeItem("taskflowMobileSession");`;
  } else {
    try {
      const token = await getValidDemoToken();
      sessionJs = `var sess={token:${JSON.stringify(token)},backendUrl:o};localStorage.setItem("taskflowMobileSession",JSON.stringify({type:"object",data:sess}));`;
    } catch (err) {
      console.error("[preview] failed to obtain demo token:", err?.message || err);
      sessionJs = `localStorage.removeItem("taskflowMobileSession");`;
    }
  }
  const uniBridge = `<script>(function(){try{
var u=(window.uni&&typeof window.uni==="object")?window.uni:{};
function lsGet(k){var v=localStorage.getItem(k);if(v==null)return"";try{var p=JSON.parse(v);if(p&&typeof p==="object"&&"type"in p&&"data"in p&&["object","string","number","boolean"].indexOf(p.type)>=0){return p.data;}}catch(e){}return v;}
function lsSet(k,val){var s=typeof val==="string"?val:JSON.stringify({type:typeof val,data:val});localStorage.setItem(k,s);}
function lsDel(k){localStorage.removeItem(k);}
function reqFn(opts){opts=opts||{};var xhr=new XMLHttpRequest();xhr.open(opts.method||"GET",opts.url,true);if(opts.timeout)xhr.timeout=opts.timeout;var h=opts.header||opts.headers||{};Object.keys(h).forEach(function(k){try{xhr.setRequestHeader(k,h[k]);}catch(e){}});xhr.onload=function(){var d=xhr.responseText;try{d=JSON.parse(d);}catch(e){}if(opts.success)opts.success({statusCode:xhr.status,data:d});};xhr.onerror=function(){if(opts.fail)opts.fail({errMsg:"request:fail"});};xhr.ontimeout=function(){if(opts.fail)opts.fail({errMsg:"request:timeout"});};var b=opts.data;if(b!==undefined&&b!==null&&typeof b!=="string")b=JSON.stringify(b);xhr.send(b===undefined?null:b);}
function socketFn(opts){opts=opts||{};var ws=new WebSocket(opts.url);var oc=[],om=[],occ=[],oer=[];var opened=false;ws.onopen=function(ev){opened=true;oc.forEach(function(f){try{f({});}catch(e){}});if(opts.success)opts.success(ev);};ws.onmessage=function(ev){om.forEach(function(f){try{f({data:ev.data});}catch(e){}});};ws.onclose=function(ev){occ.forEach(function(f){try{f({code:ev.code,reason:ev.reason});}catch(e){}});if(opts.complete)opts.complete({});};ws.onerror=function(ev){oer.forEach(function(f){try{f({errMsg:"socket error"});}catch(e){}});if(opts.fail)opts.fail({errMsg:"socket error"});};return {onOpen:function(f){if(opened){setTimeout(function(){try{f({});}catch(e){}},0);}oc.push(f);},onMessage:function(f){om.push(f);},onClose:function(f){occ.push(f);},onError:function(f){oer.push(f);},send:function(o){try{ws.send(o.data);if(o.success)o.success();}catch(e){if(o.fail)o.fail(e);}},close:function(o){o=o||{};try{ws.close(o.code||1000,o.reason||"");}catch(e){}if(o.complete)o.complete({});}};}
function ensure(){u.request=reqFn;u.connectSocket=socketFn;u.getStorageSync=lsGet;u.setStorageSync=lsSet;u.removeStorageSync=lsDel;}
ensure();
try{Object.defineProperty(window,"uni",{configurable:true,enumerable:true,get:function(){return u;},set:function(v){if(v&&typeof v==="object"&&v!==u){try{Object.keys(v).forEach(function(k){try{u[k]=v[k];}catch(e){}});}catch(e){}}ensure();}});}catch(e){}
}catch(e){console.error("uni bridge error",e);}})();</script>`;
  const inject = uniBridge + `<script>(function(){try{var o=window.location.origin;if(/^https?:\\/\\/(10\\.|192\\.168\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.)/.test(o)){localStorage.setItem("taskflowBackendUrl",o);${sessionJs}}}catch(e){}})();</script>`;
  const patched = html.includes("<head>") ? html.replace("<head>", "<head>" + inject) : inject + html;
  res.writeHead(200, { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" });
  res.end(patched);
}

async function serveStatic(req, res, urlObj) {
  const pathname = urlObj.pathname;
  let rel = decodeURIComponent(pathname);
  if (rel === "/preview" || rel === "/preview/") {
    // normalizeBackendUrl only accepts private IPv4; redirect loopback host so preview works out of the box.
    const hostHeader = String(req.headers.host || "");
    const hostName = hostHeader.split(":")[0];
    if (!isPrivateIPv4Host(hostName)) {
      const target = `http://${preferredLanHost()}:${PORT}/preview${urlObj.search || ""}`;
      res.writeHead(302, { Location: target, "Cache-Control": "no-store" });
      res.end();
      return;
    }
    const html = fs.readFileSync(shellFile);
    return send(res, 200, html, { "Content-Type": "text/html; charset=utf-8" });
  }
  if (rel === "/" || rel === "") rel = "/index.html";
  let filePath = path.resolve(webRoot, "." + rel);
  if (!filePath.startsWith(webRoot)) return send(res, 403, "Forbidden");
  if (!fs.existsSync(filePath) || fs.statSync(filePath).isDirectory()) {
    if (!rel.startsWith("/assets/") && !rel.startsWith("/static/")) {
      return serveIndexHtml(res, urlObj);
    }
    return send(res, 404, "Not found");
  }
  if (path.basename(filePath) === "index.html") {
    return serveIndexHtml(res, urlObj);
  }
  const ext = path.extname(filePath).toLowerCase();
  const type = MIME[ext] || "application/octet-stream";
  res.writeHead(200, { "Content-Type": type, "Cache-Control": "no-store" });
  fs.createReadStream(filePath).pipe(res);
}

const server = http.createServer((req, res) => {
  const url = new URL(req.url, "http://localhost");
  if (url.pathname.startsWith("/api/")) {
    const chunks = [];
    req.on("data", (c) => chunks.push(c));
    req.on("end", () => {
      const body = Buffer.concat(chunks);
      const headers = { ...req.headers };
      delete headers["origin"];
      delete headers["referer"];
      headers["host"] = `${BACKEND_HOST}:${BACKEND_PORT}`;
      headers["content-length"] = String(body.length);
      const proxyReq = http.request(
        {
          hostname: BACKEND_HOST,
          port: BACKEND_PORT,
          path: req.url,
          method: req.method,
          headers,
          timeout: 30000,
        },
        (proxyRes) => {
          const outHeaders = { ...proxyRes.headers };
          outHeaders["cache-control"] = "no-store";
          res.writeHead(proxyRes.statusCode || 502, outHeaders);
          proxyRes.pipe(res);
        },
      );
      proxyReq.on("timeout", () => proxyReq.destroy(new Error("proxy timeout")));
      proxyReq.on("error", () => {
        if (!res.headersSent) send(res, 502, JSON.stringify({ code: "BAD_GATEWAY", message: "电脑端服务未连接" }), { "Content-Type": "application/json; charset=utf-8" });
        else res.end();
      });
      if (body.length) proxyReq.write(body);
      proxyReq.end();
    });
    return;
  }
  if (req.method !== "GET" && req.method !== "HEAD") {
    return send(res, 405, "Method Not Allowed");
  }
  serveStatic(req, res, url).catch((err) => {
    send(res, 500, String(err?.message || err));
  });
});

server.on("upgrade", (req, clientSocket, head) => {
  const backendSocket = net.connect(BACKEND_PORT, BACKEND_HOST, () => {
    const lines = [`${req.method} ${req.url} HTTP/${req.httpVersion}`];
    for (const [key, value] of Object.entries(req.headers)) {
      const lk = key.toLowerCase();
      if (lk === "host" || lk === "origin" || lk === "referer") continue;
      if (Array.isArray(value)) {
        for (const v of value) lines.push(`${key}: ${v}`);
      } else if (value !== undefined) {
        lines.push(`${key}: ${value}`);
      }
    }
    lines.push(`Host: ${BACKEND_HOST}:${BACKEND_PORT}`);
    backendSocket.write(lines.join("\r\n") + "\r\n\r\n");
    if (head && head.length) backendSocket.write(head);
    clientSocket.pipe(backendSocket);
    backendSocket.pipe(clientSocket);
  });
  const cleanup = () => {
    clientSocket.destroy();
    backendSocket.destroy();
  };
  clientSocket.on("error", cleanup);
  backendSocket.on("error", cleanup);
  clientSocket.on("close", () => backendSocket.destroy());
  backendSocket.on("close", () => clientSocket.destroy());
});

server.listen(PORT, "0.0.0.0", () => {
  console.log(`TaskFlow mobile preview listening on http://0.0.0.0:${PORT}/preview (webRoot=${webRoot}, demo=${DEMO_USERNAME})`);
});
