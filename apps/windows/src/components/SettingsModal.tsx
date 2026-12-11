import type { DiscFormat } from "@holodisc/optical/dvd";
import { openExternalUrl, type BurnSpeed } from "../tauriBridge";
import { IconArrowUpRight, IconClose, IconCoffee, IconMessageSquare } from "./Icons";

interface SettingsModalProps {
  open: boolean;
  defaultFormat: DiscFormat;
  defaultSpeed: BurnSpeed;
  ejectAfter: boolean;
  onDefaultFormatChange: (fmt: DiscFormat) => void;
  onDefaultSpeedChange: (speed: BurnSpeed) => void;
  onEjectAfterChange: (v: boolean) => void;
  onClose: () => void;
}

export function SettingsModal({
  open,
  defaultFormat,
  defaultSpeed,
  ejectAfter,
  onDefaultFormatChange,
  onDefaultSpeedChange,
  onEjectAfterChange,
  onClose,
}: SettingsModalProps) {
  if (!open) return null;

  return (
    <div className="modal-backdrop" role="dialog" aria-modal="true" aria-label="Settings">
      <div className="modal-card modal-settings">
        <div className="modal-header">
          <h2>Settings</h2>
          <button type="button" className="icon-btn" onClick={onClose} aria-label="Close Settings">
            <IconClose />
          </button>
        </div>

        <div className="settings-body">
          <div className="settings-group">
            <h3>Interaction & Burn Defaults</h3>
            <div className="settings-row">
              <span>Default Disc Format</span>
              <div className="segmented settings-inline-control">
                <button
                  type="button"
                  className={`btn ${defaultFormat === "bdr" ? "btn-active" : ""}`}
                  onClick={() => onDefaultFormatChange("bdr")}
                >
                  BD-R 25 GB
                </button>
                <button
                  type="button"
                  className={`btn ${defaultFormat === "dvdr" ? "btn-active" : ""}`}
                  onClick={() => onDefaultFormatChange("dvdr")}
                >
                  DVD-R 4.7 GB
                </button>
              </div>
            </div>

            <div className="settings-row">
              <span>Default Write Speed</span>
              <select
                className="settings-inline-control"
                value={defaultSpeed}
                onChange={(e) => onDefaultSpeedChange(e.target.value as BurnSpeed)}
              >
                <option value="x2">2× (Highest clarity)</option>
                <option value="x4">4× (Recommended)</option>
                <option value="x6">6×</option>
                <option value="x8">8× (DVD-R)</option>
                <option value="max">Drive maximum</option>
              </select>
            </div>

            <label className="checkbox-row">
              <input
                type="checkbox"
                checked={ejectAfter}
                onChange={(e) => onEjectAfterChange(e.target.checked)}
              />
              Auto-eject disc when burn completes
            </label>
          </div>

          <div className="settings-group">
            <h3>About HoloDisc</h3>
            <div className="about-card">
              <div className="brand-mark" aria-hidden="true">
                <div className="brand-mark-hole" />
              </div>
              <div className="about-meta">
                <strong>HoloDisc v2.1.0</strong>
                <span>Made by Cosmo Scharf · Apache-2.0 Open Source · Local-First</span>
              </div>
            </div>

            <div className="segmented segmented-3">
              <button
                type="button"
                className="btn btn-primary"
                onClick={() => void openExternalUrl("https://buymeacoffee.com/cosmoscharf")}
              >
                <IconCoffee size={13} />
                Buy Me a Coffee
              </button>
              <button
                type="button"
                className="btn"
                onClick={() => void openExternalUrl("https://cosmoscharf.com")}
              >
                Portfolio
              </button>
              <button
                type="button"
                className="btn"
                onClick={() => void openExternalUrl("https://github.com/blosmo/holodisc/issues")}
              >
                <IconMessageSquare size={13} />
                Send Feedback
              </button>
            </div>

            <div className="segmented segmented-3">
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => void openExternalUrl("https://www.holodisc.app/#hardware")}
              >
                <span>Hardware Guide</span>
                <IconArrowUpRight size={11} />
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => void openExternalUrl("https://github.com/blosmo/holodisc")}
              >
                <span>GitHub Source</span>
                <IconArrowUpRight size={11} />
              </button>
              <button
                type="button"
                className="btn btn-compact"
                onClick={() => void openExternalUrl("https://x.com/cosmoscharf")}
              >
                <span>@cosmoscharf</span>
                <IconArrowUpRight size={11} />
              </button>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
