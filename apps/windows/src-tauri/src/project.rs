//! Portable `.holodisc` project bundle I/O matching `core/schema/holodisc-project.v1.schema.json`
//! and macOS `ProjectStore` (`project.json` + binary `assets/*.bin` `HDM1` meshes).

use serde::{Deserialize, Serialize};
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct CurvedTextSpec {
    pub text: String,
    #[serde(default = "default_font_family")]
    pub font_family: String,
    #[serde(default)]
    pub font_style: Option<String>,
    #[serde(default = "default_font_size")]
    pub font_size_mm: f64,
    #[serde(default = "default_tracking")]
    pub tracking_em: f64,
    #[serde(default = "default_extrusion")]
    pub extrusion_depth_mm: f64,
    #[serde(default)]
    pub bevel_mm: Option<f64>,
    #[serde(default)]
    pub arc_span_deg: Option<f64>,
    #[serde(default)]
    pub flip_for_bottom_arc: bool,
}

fn default_font_family() -> String {
    "Segoe UI".to_string()
}
fn default_font_size() -> f64 {
    5.2
}
fn default_tracking() -> f64 {
    0.10
}
fn default_extrusion() -> f64 {
    1.2
}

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
    pub rotation_deg: Option<f64>,
    #[serde(default)]
    pub yaw3_d_deg: Option<f64>,
    #[serde(default)]
    pub pitch3_d_deg: Option<f64>,
    #[serde(default)]
    pub roll3_d_deg: Option<f64>,
    #[serde(default)]
    pub depth_scale: Option<f64>,
    #[serde(default)]
    pub z_offset_mm: Option<f64>,
    #[serde(default)]
    pub curve_around_disc: Option<bool>,
    #[serde(default)]
    pub curve_strength: Option<f64>,
    #[serde(default)]
    pub carrier_period_um: Option<f64>,
    #[serde(default)]
    pub spectral_tint: Option<String>,
    #[serde(default)]
    pub symmetry_mode: Option<String>,
    #[serde(default)]
    pub repeat_count: Option<u32>,
    #[serde(default)]
    pub symmetry_spacing: Option<f64>,
    #[serde(default)]
    pub cover_zoom: Option<f64>,
    #[serde(default)]
    pub cover_offset_x_mm: Option<f64>,
    #[serde(default)]
    pub cover_offset_y_mm: Option<f64>,
    #[serde(default)]
    pub model_id: Option<String>,
    #[serde(default)]
    pub obj_text: Option<String>,
    /// macOS `.holodisc` package relative mesh reference (`assets/<name>.bin`, HDM1 format).
    #[serde(default)]
    pub mesh: Option<String>,
    #[serde(default)]
    pub text: Option<CurvedTextSpec>,
    #[serde(default)]
    pub image_data_url: Option<String>,
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HoloDiscProject {
    #[serde(default = "default_schema_version")]
    pub schema_version: u32,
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
    #[serde(default = "default_azimuth")]
    pub light_azimuth_deg: f64,
    #[serde(default)]
    pub spiral_shear_trim_deg: f64,
    #[serde(default)]
    pub stereo_view_preset: Option<String>,
    #[serde(default = "default_views")]
    pub views: u32,
    #[serde(default)]
    pub layers: Vec<HoloDiscLayer>,
}

fn default_schema_version() -> u32 {
    1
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
fn default_azimuth() -> f64 {
    225.0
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

/// Decode a macOS `HDM1` binary mesh asset into Wavefront OBJ text so cross-platform
/// `.holodisc` bundles open seamlessly on Windows without losing custom 3D models.
fn decode_hdm1_to_obj(bytes: &[u8]) -> Result<String, String> {
    if bytes.len() < 12 || &bytes[0..4] != b"HDM1" {
        return Err("Not a valid HDM1 mesh asset".to_string());
    }
    let v_count = u32::from_le_bytes(bytes[4..8].try_into().unwrap()) as usize;
    let i_count = u32::from_le_bytes(bytes[8..12].try_into().unwrap()) as usize;
    if v_count == 0 || i_count == 0 || i_count % 3 != 0 || v_count > 2_000_000 || i_count > 6_000_000 {
        return Err(format!("Unsupported HDM1 mesh counts ({v_count} verts, {i_count} indices)"));
    }
    let expected = 12usize
        .saturating_add(v_count.saturating_mul(24))
        .saturating_add(i_count.saturating_mul(4));
    if bytes.len() != expected {
        return Err(format!("Truncated HDM1 mesh: got {} bytes, expected {expected}", bytes.len()));
    }

    let mut obj = String::with_capacity(v_count * 26 + i_count * 8);
    let mut off = 12;
    for _ in 0..v_count {
        let x = f32::from_le_bytes(bytes[off..off + 4].try_into().unwrap());
        let y = f32::from_le_bytes(bytes[off + 4..off + 8].try_into().unwrap());
        let z = f32::from_le_bytes(bytes[off + 8..off + 12].try_into().unwrap());
        off += 12;
        obj.push_str(&format!("v {x:.5} {y:.5} {z:.5}\n"));
    }
    // Skip normals (v_count * 12 bytes)
    off += v_count * 12;
    for tri in 0..(i_count / 3) {
        let base = off + tri * 12;
        let a = u32::from_le_bytes(bytes[base..base + 4].try_into().unwrap()) as usize;
        let b = u32::from_le_bytes(bytes[base + 4..base + 8].try_into().unwrap()) as usize;
        let c = u32::from_le_bytes(bytes[base + 8..base + 12].try_into().unwrap()) as usize;
        if a < v_count && b < v_count && c < v_count {
            obj.push_str(&format!("f {} {} {}\n", a + 1, b + 1, c + 1));
        }
    }
    Ok(obj)
}

fn is_safe_asset_ref(reference: &str) -> bool {
    if !reference.starts_with("assets/") {
        return false;
    }
    let name = &reference["assets/".len()..];
    !name.is_empty() && !name.contains('/') && !name.contains('\\') && name != "." && name != ".."
}

pub fn load_project(path: &Path) -> Result<HoloDiscProject, String> {
    let json_path = resolve_project_json_path(path);
    let raw = fs::read_to_string(&json_path)
        .map_err(|e| format!("Could not read project '{}': {e}", json_path.display()))?;
    let mut project: HoloDiscProject =
        serde_json::from_str(&raw).map_err(|e| format!("Invalid HoloDisc project JSON: {e}"))?;

    if let Some(pkg_dir) = json_path.parent() {
        for layer in &mut project.layers {
            if layer.kind == "model3D" && layer.obj_text.is_none() {
                if let Some(ref mesh_ref) = layer.mesh {
                    if is_safe_asset_ref(mesh_ref) {
                        let asset_path = pkg_dir.join(mesh_ref);
                        if let Ok(bytes) = fs::read(&asset_path) {
                            if let Ok(obj) = decode_hdm1_to_obj(&bytes) {
                                layer.obj_text = Some(obj);
                            }
                        }
                    }
                }
            }
        }
    }

    Ok(project)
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
            schema_version: 1,
            title: "Windows Studio Test".to_string(),
            disc_format: "dvdr47".to_string(),
            media_preset: "dvdR47".to_string(),
            render_style: "stereoParallax3D".to_string(),
            disc_span: "full".to_string(),
            light_elevation_deg: 35.0,
            light_azimuth_deg: 225.0,
            spiral_shear_trim_deg: -3.0,
            stereo_view_preset: Some("continuousFullBand8".to_string()),
            views: 16,
            layers: vec![
                HoloDiscLayer {
                    id: "layer-1".to_string(),
                    name: "Star Mesh".to_string(),
                    kind: "model3D".to_string(),
                    is_visible: true,
                    fill_mode: Some("cover".to_string()),
                    radius_mm: Some(41.0),
                    angle_deg: Some(90.0),
                    scale: Some(10.0),
                    rotation_deg: Some(0.0),
                    yaw3_d_deg: Some(15.0),
                    pitch3_d_deg: Some(10.0),
                    roll3_d_deg: Some(0.0),
                    depth_scale: Some(1.0),
                    z_offset_mm: Some(0.0),
                    curve_around_disc: Some(false),
                    curve_strength: Some(0.0),
                    carrier_period_um: Some(1.19),
                    spectral_tint: Some("neutral".to_string()),
                    symmetry_mode: Some("none".to_string()),
                    repeat_count: Some(1),
                    symmetry_spacing: Some(1.0),
                    cover_zoom: Some(1.0),
                    cover_offset_x_mm: Some(0.0),
                    cover_offset_y_mm: Some(0.0),
                    model_id: Some("star".to_string()),
                    obj_text: None,
                    mesh: None,
                    text: None,
                    image_data_url: None,
                },
                HoloDiscLayer {
                    id: "layer-2".to_string(),
                    name: "HOLODISC".to_string(),
                    kind: "curvedText3D".to_string(),
                    is_visible: true,
                    fill_mode: Some("ring".to_string()),
                    radius_mm: Some(50.5),
                    angle_deg: Some(90.0),
                    scale: Some(1.0),
                    rotation_deg: Some(0.0),
                    yaw3_d_deg: None,
                    pitch3_d_deg: None,
                    roll3_d_deg: None,
                    depth_scale: Some(1.0),
                    z_offset_mm: Some(0.0),
                    curve_around_disc: Some(true),
                    curve_strength: Some(1.0),
                    carrier_period_um: Some(1.19),
                    spectral_tint: Some("warmGold".to_string()),
                    symmetry_mode: Some("none".to_string()),
                    repeat_count: Some(1),
                    symmetry_spacing: Some(1.0),
                    cover_zoom: None,
                    cover_offset_x_mm: None,
                    cover_offset_y_mm: None,
                    model_id: None,
                    obj_text: None,
                    mesh: None,
                    text: Some(CurvedTextSpec {
                        text: "HOLODISC".to_string(),
                        font_family: "Segoe UI".to_string(),
                        font_style: Some("Bold".to_string()),
                        font_size_mm: 5.2,
                        tracking_em: 0.14,
                        extrusion_depth_mm: 0.4,
                        bevel_mm: Some(0.05),
                        arc_span_deg: None,
                        flip_for_bottom_arc: false,
                    }),
                    image_data_url: None,
                },
            ],
        };

        save_project(&dir, &project).unwrap();
        let loaded = load_project(&dir).unwrap();
        assert_eq!(loaded.title, "Windows Studio Test");
        assert_eq!(loaded.layers.len(), 2);
        assert_eq!(loaded.layers[1].text.as_ref().unwrap().text, "HOLODISC");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn decodes_macos_hdm1_binary_mesh() {
        let mut hdm1 = Vec::new();
        hdm1.extend_from_slice(b"HDM1");
        hdm1.extend_from_slice(&3u32.to_le_bytes());
        hdm1.extend_from_slice(&3u32.to_le_bytes());
        for (x, y, z) in [(0.0f32, 0.0f32, 0.0f32), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0)] {
            hdm1.extend_from_slice(&x.to_le_bytes());
            hdm1.extend_from_slice(&y.to_le_bytes());
            hdm1.extend_from_slice(&z.to_le_bytes());
        }
        for _ in 0..3 {
            for c in [0.0f32, 0.0, 1.0] {
                hdm1.extend_from_slice(&c.to_le_bytes());
            }
        }
        for idx in [0u32, 1, 2] {
            hdm1.extend_from_slice(&idx.to_le_bytes());
        }
        let obj = decode_hdm1_to_obj(&hdm1).unwrap();
        assert!(obj.contains("v 1.00000 0.00000 0.00000"));
        assert!(obj.contains("f 1 2 3"));
    }
}
