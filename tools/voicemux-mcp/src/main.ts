#!/usr/bin/env node
import { createServer } from "./server.js";
import { execTmux } from "./tmux.js";
import { assertUsableToken } from "./validate.js";

const HOST = "127.0.0.1";
const DEFAULT_PORT = 7311;

function main(): void {
  const token = process.env.VOICEMUX_MCP_TOKEN;
  try {
    assertUsableToken(token);
  } catch (error) {
    console.error(`voicemux-mcp: ${(error as Error).message}; refusing to start.`);
    process.exit(1);
  }
  const port = Number(process.env.VOICEMUX_MCP_PORT ?? DEFAULT_PORT);
  if (!Number.isInteger(port) || port < 1 || port > 65535) {
    console.error(`voicemux-mcp: VOICEMUX_MCP_PORT must be a port number; refusing to start.`);
    process.exit(1);
  }
  const allowedOrigins = (process.env.VOICEMUX_MCP_ALLOWED_ORIGINS ?? "")
    .split(",")
    .map((origin) => origin.trim())
    .filter((origin) => origin.length > 0);

  const server = createServer({ token, tmux: execTmux, allowedOrigins });
  server.listen(port, HOST, () => {
    console.log(`voicemux-mcp: listening on http://${HOST}:${port}/mcp`);
  });
}

main();
