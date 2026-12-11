//! Portable `.holodisc` project bundle I/O matching `core/schema/holodisc-project.v1.schema.json`.

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HoloDiscLayer {
    pub id: String,
    pub name: String,
    pub kind: String,
    #[serde(default = "default_true")]
    pub is_visible: bool,
    #[serde(default)]
    pub fill_mode: Option<String>,
    #[serde(default)]
    pub radius_mm: Option<f64>,
    #[serde(default)]
    pub angle_deg: Option<f64>,
    #[serde(default)]
    pub scale: Option<f64>,
    #[serde(default)]
    pub depth_scale: Option<f64>,
    #[serde(default)]
    pub z_offset_mm: Option<f64>,
    #[serde(default)]
    pub model_id: Option<String>,
    #[serde(default)]
    pub obj_text: Option<String>,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HoloDiscProject {
    pub title: String,
    #[serde(default = "default_disc_format")]
    pub disc_format: String,
    #[serde(default = "default_media_preset")]
    pub media_preset: String,
    #[serde(default = "default_render_style")]
    pub render_style: String,
    #[serde(default = "default_disc_span")]
    pub disc_span: String,
    #[serde(default = "default_elevation")]
    pub light_elevation_deg: f64,
    #[serde(default = "default_views")]
    pub views: u32,
    #[serde(default)]
    pub layers: Vec<HoloDiscLayer>,
}

fn default_disc_format() -> String {
    "bdr25".to_string()
}
fn default_media_preset() -> String {
    "cmcmagBA5".to_string()
}
fn default_render_style() -> String {
    "stereoParallax3D".to_string()
}
fn default_disc_span() -> String {
    "full".to_string()
}
fn default_elevation() -> f64 {
    35.0
}
fn default_views() -> u32 {
    16
}

fn resolve_project_json_path(path: &Path) -> PathBuf {
    if path.is_dir() || path.extension().and_then(|s| s.to_str()) == Some("holodisc") {
        path.join("project.json")
    } else {
        path.to_path_buf()
    }
}

pub fn load_project(path: &Path) -> Result<HoloDiscProject, String> {
    let json_path = resolve_project_json_path(path);
    let raw = fs::read_to_string(&json_path)
        .map_err(|e| format!("Could not read project '{}': {e}", json_path.display()))?;
    serde_json::from_str(&raw).map_err(|e| format!("Invalid HoloDisc project JSON: {e}"))
}

pub fn save_project(path: &Path, project: &HoloDiscProject) -> Result<String, String> {
    let json_path = resolve_project_json_path(path);
    if let Some(parent) = json_path.parent() {
        fs::create_dir_all(parent)
            .map_err(|e| format!("Could not create project directory: {e}"))?;
    }
    let payload = serde_json::to_string_pretty(project)
        .map_err(|e| format!("Could not serialize project: {e}"))?;
    fs::write(&json_path, payload)
        .map_err(|e| format!("Could not write project '{}': {e}", json_path.display()))?;
    Ok(json_path.display().to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trips_portable_holodisc_bundle() {
        let dir = std::env::temp_dir().join("holodisc-win-test-roundtrip.holodisc");
        let _ = fs::remove_dir_all(&dir);
        let project = HoloDiscProject {
            title: "Windows Studio Test".to_string(),
            disc_format: "dvdr47".to_string(),
            media_preset: "dvdR47".to_string(),
            render_style: "stereoParallax3D".to_string(),
            disc_span: "full".to_string(),
            light_elevation_deg: 35.0,
            views: 16,
            layers: vec![HoloDiscLayer {
                id: "layer-1".to_string(),
                name: "Star Mesh".to_string(),
                kind: "model3D".to_string(),
                is_visible: true,
                fill_mode: Some("cover".to_string()),
                radius_mm: Some(41.0),
                angle_deg: Some(0.0),
                scale: Some(1.0),
                depth_scale: Some(1.0),
                z_offset_mm: Some(0.0),
                model_id: Some("star".to_string()),
                obj_text: None,
            }],
        };

        save_project(&dir, &project).unwrap();
        let loaded = load_project(&dir).unwrap();
        assert_eq!(loaded.title, "Windows Studio Test");
        assert_eq!(loaded.disc_format, "dvdr47");
        assert_eq!(loaded.layers.len(), 1);
        let _ = fs::remove_dir_all(&dir);
    }
}
