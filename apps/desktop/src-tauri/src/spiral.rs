//! The measured track of one pack of discs. Port of `fittedSpiral` in
//! `src/bd/mediaStock.ts`. Both must place every sector at the same point.

use std::f64::consts::TAU;

use serde::{Deserialize, Serialize};

const STEPS: usize = 262_144;

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SpiralFit {
    pub sectors: u64,
    pub sector_length_mm: f64,
    pub inner: f64,
    pub outer: f64,
    pub pitch: [f64; 3],
    #[serde(default)]
    pub correction_deg_per_mm: f64,
}

pub struct FittedSpiral {
    fit: SpiralFit,
    /// −1 for DVD, 1 for CD and Blu-ray. DVD packs were set on mirrored prints.
    twist_sign: f64,
    distance: Vec<f64>,
    turns: Vec<f64>,
    scale: f64,
}

impl FittedSpiral {
    pub fn new(fit: SpiralFit, twist_sign: f64) -> Result<Self, String> {
        let SpiralFit { sectors, sector_length_mm, inner, outer, pitch: [a, b, c], correction_deg_per_mm } = fit;
        let span = outer - inner;
        let finite = [inner, outer, sector_length_mm, a, b, c, correction_deg_per_mm].iter().all(|v| v.is_finite());
        if !finite || inner < 20.0 || outer > 60.0 || span <= 0.0 || sectors == 0 || sector_length_mm <= 0.0
            || sector_length_mm > 25.0 || a.abs() + b.abs() + c.abs() >= 1.0 || correction_deg_per_mm.abs() > 10.0
        {
            return Err("This disc profile is damaged. Measure the disc again.".into());
        }
        let mut distance = vec![0.0; STEPS + 1];
        let mut turns = vec![0.0; STEPS + 1];
        for i in 0..STEPS {
            let x = (i as f64 + 0.5) / STEPS as f64;
            let dt = span / STEPS as f64 / (1.0 + x * (a + x * (b + x * c)));
            turns[i + 1] = turns[i] + dt;
            distance[i + 1] = distance[i] + 2.0 * std::f64::consts::PI * (inner + span * x) * dt;
        }
        let scale = distance[STEPS] / (sector_length_mm * sectors as f64);
        Ok(Self { fit, twist_sign, distance, turns, scale })
    }

    /// Radius in mm and unwrapped angle in radians. The track runs clockwise, seen from the
    /// shiny side, on every disc. Clamped to the fitted length.
    pub fn locate(&self, sector: f64) -> (f64, f64) {
        let d = sector.clamp(0.0, self.fit.sectors as f64) * self.fit.sector_length_mm * self.scale;
        let i = self.distance.partition_point(|&v| v < d).clamp(1, STEPS) - 1;
        let u = (d - self.distance[i]) / (self.distance[i + 1] - self.distance[i]);
        let radius = self.fit.inner + (self.fit.outer - self.fit.inner) * ((i as f64 + u) / STEPS as f64);
        let turns = (self.turns[i] + u * (self.turns[i + 1] - self.turns[i])) / self.scale;
        let twist = (self.fit.correction_deg_per_mm * (radius - self.fit.inner)).to_radians();
        (radius, self.twist_sign * twist - TAU * turns)
    }

    pub fn inner_mm(&self) -> f64 {
        self.fit.inner
    }
}
