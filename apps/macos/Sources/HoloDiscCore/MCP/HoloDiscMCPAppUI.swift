import Foundation

/// Self-contained MCP App (`ui://holodisc/preview`, `text/html;profile=mcp-app`)
/// rendered inside MCP Apps-capable hosts (Claude, ChatGPT, VS Code, Cursor) when
/// `render_preview` runs. Zero external network calls; receives structured tool
/// results via JSON-RPC `postMessage` (`ui/notifications/tool-result`).
public enum HoloDiscMCPAppUI {
    public static let previewResourceURI = "ui://holodisc/preview"
    public static let mimeType = "text/html;profile=mcp-app"

    public static var cspMetadata: [String: Any] {
        [
            "ui": [
                "csp": [
                    "connectDomains": [String](),
                    "resourceDomains": [String](),
                ],
                "prefersBorder": true,
            ]
        ]
    }

    public static let previewHTML: String = """
    <!doctype html>
    <html lang="en">
    <head>
    <meta charset="utf-8" />
    <meta name="viewport" content="width=device-width,initial-scale=1" />
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:;" />
    <title>HoloDisc Optical Preview</title>
    <style>
      :root {
        color-scheme: dark;
        --bg: #0c0e14;
        --panel: #151822;
        --line: rgba(255,255,255,0.10);
        --text: #eef1f7;
        --muted: #9aa3b2;
        --accent: #38bdf8;
        --ok: #34d399;
        --warn: #fbbf24;
      }
      * { box-sizing: border-box; }
      body {
        margin: 0;
        padding: 16px;
        background: var(--bg);
        color: var(--text);
        font: 13px/1.45 -apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif;
      }
      .header {
        display: flex;
        align-items: center;
        justify-content: space-between;
        gap: 12px;
        margin-bottom: 12px;
      }
      .title { font-size: 15px; font-weight: 600; margin: 0; }
      .meta { color: var(--muted); font-size: 12px; }
      .tabs { display: flex; gap: 6px; }
      .tab {
        appearance: none;
        border: 1px solid var(--line);
        background: var(--panel);
        color: var(--muted);
        border-radius: 999px;
        padding: 5px 12px;
        font: 600 12px/1 -apple-system, system-ui, sans-serif;
        cursor: pointer;
      }
      .tab.active {
        background: rgba(56,189,248,0.18);
        border-color: rgba(56,189,248,0.55);
        color: var(--text);
      }
      .stage {
        background: #06070a;
        border: 1px solid var(--line);
        border-radius: 12px;
        padding: 12px;
        display: flex;
        align-items: center;
        justify-content: center;
        min-height: 260px;
      }
      .stage img {
        max-width: 100%;
        height: auto;
        border-radius: 8px;
        display: block;
      }
      .empty { color: var(--muted); text-align: center; padding: 36px 12px; }
      .stats {
        display: grid;
        grid-template-columns: repeat(auto-fit, minmax(120px, 1fr));
        gap: 8px;
        margin-top: 12px;
      }
      .stat {
        background: var(--panel);
        border: 1px solid var(--line);
        border-radius: 10px;
        padding: 9px 11px;
      }
      .stat-label { color: var(--muted); font-size: 11px; }
      .stat-val { font-size: 14px; font-weight: 600; margin-top: 2px; font-variant-numeric: tabular-nums; }
      .ok { color: var(--ok); }
      .warn { color: var(--warn); }
    </style>
    </head>
    <body>
      <div class="header">
        <div>
          <h1 class="title" id="title">HoloDisc Optical Preview</h1>
          <div class="meta" id="subtitle">Waiting for render_preview result…</div>
        </div>
        <div class="tabs">
          <button class="tab active" id="btn-optical" type="button">Optical Angles</button>
          <button class="tab" id="btn-depth" type="button">Stereo Depth</button>
        </div>
      </div>
      <div class="stage" id="stage">
        <div class="empty">Run <code>render_preview</code> to inspect diffraction angles and 3D depth relief.</div>
      </div>
      <div class="stats" id="stats"></div>
      <script>
        (function () {
          let currentData = null;
          let activeTab = "optical";
          const titleEl = document.getElementById("title");
          const subtitleEl = document.getElementById("subtitle");
          const stageEl = document.getElementById("stage");
          const statsEl = document.getElementById("stats");
          const btnOptical = document.getElementById("btn-optical");
          const btnDepth = document.getElementById("btn-depth");

          function render() {
            if (!currentData) return;
            titleEl.textContent = currentData.title || "HoloDisc Project";
            subtitleEl.textContent = [
              currentData.renderStyle,
              currentData.layerCount != null ? currentData.layerCount + " layers" : null,
              currentData.totalClusters != null ? currentData.totalClusters.toLocaleString() + " clusters" : null
            ].filter(Boolean).join(" · ");

            const src = activeTab === "depth"
              ? (currentData.anaglyphDepthDataUrl || currentData.opticalMultiAngleDataUrl)
              : (currentData.opticalMultiAngleDataUrl || currentData.anaglyphDepthDataUrl);

            if (src && typeof src === "string" && src.startsWith("data:image/png;base64,")) {
              stageEl.innerHTML = "";
              const img = document.createElement("img");
              img.src = src;
              img.alt = activeTab === "depth" ? "Anaglyph stereo depth preview" : "Multi-angle optical diffraction preview";
              stageEl.appendChild(img);
            }

            const items = [
              { label: "Disc Coverage", val: currentData.coveragePercent != null ? currentData.coveragePercent.toFixed(1) + "%" : "—" },
              { label: "Dark Field", val: currentData.darkFieldPercent != null ? currentData.darkFieldPercent.toFixed(1) + "%" : "—" },
              { label: "Hub Clearance", val: currentData.hubClearanceWarning ? "Check Hub" : "Clear", cls: currentData.hubClearanceWarning ? "warn" : "ok" },
              { label: "Outer Rim", val: currentData.rimClearanceWarning ? "Check Rim" : "Clear", cls: currentData.rimClearanceWarning ? "warn" : "ok" },
            ];
            statsEl.innerHTML = items.map(function (it) {
              return '<div class="stat"><div class="stat-label">' + it.label +
                '</div><div class="stat-val ' + (it.cls || '') + '">' + it.val + '</div></div>';
            }).join("");
          }

          btnOptical.addEventListener("click", function () {
            activeTab = "optical";
            btnOptical.classList.add("active");
            btnDepth.classList.remove("active");
            render();
          });
          btnDepth.addEventListener("click", function () {
            activeTab = "depth";
            btnDepth.classList.add("active");
            btnOptical.classList.remove("active");
            render();
          });

          window.addEventListener("message", function (event) {
            if (event.source !== window.parent) return;
            const msg = event.data;
            if (!msg || typeof msg !== "object") return;
            if (msg.method === "ui/notifications/tool-result" && msg.params) {
              currentData = msg.params.structuredContent || msg.params;
              render();
            } else if (msg.structuredContent) {
              currentData = msg.structuredContent;
              render();
            }
          });

          try {
            window.parent.postMessage({
              jsonrpc: "2.0",
              id: 1,
              method: "ui/initialize",
              params: {
                appInfo: { name: "HoloDisc Optical Preview", version: "2.0.0" },
                appCapabilities: {},
                protocolVersion: "2026-01-26"
              }
            }, "*");
          } catch (_) {}
        })();
      </script>
    </body>
    </html>
    """
}
