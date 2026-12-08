import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { defineConfig, normalizePath } from "vite";

/*
 * Writes src/projects.json into index.html at <!-- projects -->, so the list is
 * plain HTML that search engines and visitors without JavaScript can read.
 *
 * The page shows, in file order: title (or name), summary (or description), kind,
 * dates, contributions, achievements, technologies and any link that is not null.
 * Projects listed under "parts" appear inside the project they belong to.
 */

const dataFile = fileURLToPath(new URL("./src/projects.json", import.meta.url));

const linkNames = {
  team: "Team website",
  github: "Code on GitHub",
  paper: "Read the paper",
  demo: "Open the live site",
  helix: "DNA Helix Studio, made for the wiki",
  original: "The original Cell-Identifier",
  changed: "My rebuilt version on GitHub",
};

const escape = (text) =>
  String(text).replace(
    /[&<>"]/g,
    (char) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[char],
  );

const month = (date) =>
  new Date(`${date}-01T00:00:00Z`).toLocaleDateString("en-US", {
    month: "short",
    year: "numeric",
    timeZone: "UTC",
  });

function dates({ start_date: start, end_date: end, status }) {
  if (end) return `${month(start)} to ${month(end)}`;
  if (/development/i.test(status ?? "")) return `In development since ${month(start)}`;
  if (/active/i.test(status ?? "")) return `Since ${month(start)}`;
  return `Started ${month(start)}`;
}

function renderDetails(project) {
  const links = Object.entries(project.links ?? {}).filter(([, url]) => url);
  const row = (label, value) => `<div><dt>${label}</dt><dd>${value}</dd></div>`;

  return `<div class="project-more">
            <ul>
              ${project.contributions.map((item) => `<li>${escape(item)}</li>`).join("\n              ")}
            </ul>
            <dl>
              ${[
                project.achievements?.length &&
                  row("Award", project.achievements.map(escape).join("<br />")),
                row("Tools", project.technologies.map(escape).join(", ")),
                links.length &&
                  row(
                    "Links",
                    links
                      .map(([key, url]) => `<a href="${escape(url)}" target="_blank" rel="noopener">${linkNames[key] ?? escape(key)}</a>`)
                      .join("<br />"),
                  ),
              ]
                .filter(Boolean)
                .join("\n              ")}
            </dl>
          </div>`;
}

function renderPart(part) {
  return `
          <section class="project-part" id="${escape(part.id)}">
            <div class="project-part-head">
              <h4>${escape(part.title ?? part.name)}</h4>
              <p class="project-summary">${escape(part.summary ?? part.description)}</p>
              <p>${escape(part.kind ?? part.category.join(", "))}</p>
            </div>
            ${renderDetails(part)}
          </section>`;
}

function renderProject(project, index) {
  return `
        <details class="project" name="work" id="${escape(project.id)}"${index === 0 ? " open" : ""}>
          <summary>
            <h3>${escape(project.title ?? project.name)}</h3>
            <p class="project-summary">${escape(project.summary ?? project.description)}</p>
            <div class="project-meta">
              <p>${escape(project.kind ?? project.category.join(", "))}</p>
              <p>${dates(project)}</p>
            </div>
          </summary>
          ${renderDetails(project)}${(project.parts ?? []).map(renderPart).join("")}
        </details>`;
}

const projectList = {
  name: "project-list",
  configureServer(server) {
    server.watcher.add(dataFile);
    server.watcher.on("change", (file) => {
      if (normalizePath(file) === normalizePath(dataFile)) server.ws.send({ type: "full-reload" });
    });
  },
  transformIndexHtml: {
    order: "pre",
    handler(html) {
      const { projects } = JSON.parse(readFileSync(dataFile, "utf8"));
      // A function, so "$3,300" in the data is not read as a replacement pattern.
      return html.replace("<!-- projects -->", () => projects.map(renderProject).join("\n"));
    },
  },
};

export default defineConfig({
  plugins: [projectList],
});
