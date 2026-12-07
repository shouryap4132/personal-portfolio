// Prints resume/resume.html to public/shourya-patel-resume.pdf using Edge or Chrome.
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const browser = [
  "C:/Program Files/Google/Chrome/Application/chrome.exe",
  "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe",
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  "/usr/bin/google-chrome",
].find(existsSync);
if (!browser) throw new Error("Install Chrome or Edge to export the resume.");

const output = fileURLToPath(new URL("../public/shourya-patel-resume.pdf", import.meta.url));
execFileSync(
  browser,
  [
    "--headless",
    "--disable-gpu",
    "--no-pdf-header-footer",
    "--allow-file-access-from-files",
    `--user-data-dir=${mkdtempSync(join(tmpdir(), "resume-"))}`,
    `--print-to-pdf=${output}`,
    new URL("./resume.html", import.meta.url).href,
  ],
  { stdio: "ignore", timeout: 60_000 },
);
console.log(`Saved ${output}`);
