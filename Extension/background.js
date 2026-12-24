// Hawkeye Page Reader: the link between Hawkeye and the page in front.
//
// Hawkeye's helper (Hawkeye's own binary, started by the browser through native messaging) passes
// on Hawkeye's requests. Each one is answered by running the reader in page.js in the active tab of
// the last focused window, then and there: no script stays in pages, and nothing is sent unasked.

import { read } from "./page.js";

const HOST = "local.hawkeye.page";
const VERSION = chrome.runtime.getManifest().version;

let port = null;
let retry = 1000;

function connect() {
  if (port) return;
  port = chrome.runtime.connectNative(HOST);
  port.onMessage.addListener(onRequest);
  port.onDisconnect.addListener(() => {
    console.warn("Hawkeye helper disconnected:", chrome.runtime.lastError?.message ?? "no reason given");
    port = null;
    setTimeout(connect, retry);
    retry = Math.min(retry * 2, 60_000);
  });
}

async function onRequest(message) {
  retry = 1000;
  let reply;
  try {
    reply = await handle(message);
  } catch (error) {
    reply = { error: String(error?.message ?? error) };
  }
  port?.postMessage({ id: message.id, ...reply });
}

async function handle({ op, ...args }) {
  if (op === "ping") return { pong: true, version: VERSION };
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!tab?.id) return { error: "no active tab" };
  // Browser pages (settings, the new tab page, the web store) can't be read.
  let results;
  try {
    results = await chrome.scripting.executeScript({
      target: { tabId: tab.id, frameIds: [0] },
      func: read,
      args: [op, args],
    });
  } catch (error) {
    return { error: `can't read this page: ${error?.message ?? error}`, url: tab.url ?? "" };
  }
  return results?.[0]?.result ?? { error: "no answer from the page" };
}

chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();
