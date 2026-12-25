const http = require("node:http");

const mode = process.argv[2] || "success";
const port = Number(process.argv[3]);
if (!Number.isInteger(port) || port < 1024 || port > 65535) {
  throw new Error("Pass a valid mock server port.");
}

const response = (res, status, body) => {
  res.writeHead(status, { "Content-Type": "application/json" });
  res.end(JSON.stringify(body));
};

http.createServer((request, res) => {
  let body = "";
  request.setEncoding("utf8");
  request.on("data", (chunk) => {
    body += chunk;
  });
  request.on("end", () => {
    if (mode === "timeout") {
      setTimeout(() => response(res, 200, {
        model: "mock-model",
        choices: [{ message: { content: "late response" } }],
      }), 3000);
      return;
    }
    if (mode === "upstream") {
      response(res, 500, { error: "mock upstream failure" });
      return;
    }
    response(res, 200, {
      model: "mock-model",
      choices: [{ message: { content: "Use a short checklist." } }],
    });
  });
}).listen(port, "127.0.0.1");
