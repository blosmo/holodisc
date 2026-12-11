import { IconClose, IconCube, IconImport, IconTrash } from "./Icons";

export interface SavedAssetEntry {
  id: string;
  name: string;
  triangles: number;
  savedAt: string;
  objText: string;
}

interface SavedAssetsModalProps {
  open: boolean;
  assets: SavedAssetEntry[];
  onInsertAsset: (asset: SavedAssetEntry) => void;
  onDeleteAsset: (id: string) => void;
  onImportNew: () => void;
  onClose: () => void;
}

export function SavedAssetsModal({
  open,
  assets,
  onInsertAsset,
  onDeleteAsset,
  onImportNew,
  onClose,
}: SavedAssetsModalProps) {
  if (!open) return null;

  return (
    <div className="modal-backdrop" role="dialog" aria-modal="true" aria-label="Saved 3D Assets">
      <div className="modal-card modal-settings">
        <div className="modal-header">
          <h2>Saved 3D Assets</h2>
          <div className="home-header-actions">
            <button type="button" className="btn btn-compact" onClick={onImportNew}>
              <IconImport size={13} />
              Import .OBJ / .STL
            </button>
            <button type="button" className="icon-btn" onClick={onClose} aria-label="Close">
              <IconClose />
            </button>
          </div>
        </div>

        <div className="settings-body">
          {assets.length === 0 ? (
            <div className="empty-layer-hint">
              Imported .OBJ and .STL 3D models are saved here automatically for reuse across discs.
            </div>
          ) : (
            <div className="media-list">
              {assets.map((asset) => (
                <div key={asset.id} className="media-item">
                  <button
                    type="button"
                    className="saved-asset-main"
                    onClick={() => onInsertAsset(asset)}
                  >
                    <IconCube size={14} className="accent-icon" />
                    <span className="saved-asset-name">{asset.name}</span>
                    <span className="saved-asset-meta">{asset.triangles.toLocaleString()} tris</span>
                  </button>
                  <button
                    type="button"
                    className="icon-ghost icon-danger"
                    title="Remove from Saved 3D Assets"
                    onClick={() => onDeleteAsset(asset.id)}
                  >
                    <IconTrash size={12} />
                  </button>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
