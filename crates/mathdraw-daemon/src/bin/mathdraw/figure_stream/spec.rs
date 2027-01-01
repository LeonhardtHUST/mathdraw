//! Closed external data types; no paths, executable source or implicit sample grids.
use super::{err, ErrInfo, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

pub(super) const MAX_CONTROL: usize = 8192;
pub(super) const MAX_CHUNK: usize = 256 * 1024;
pub(super) const MAX_INPUT: usize = 4 * 1024 * 1024;
pub(super) const MAX_ROWS: usize = 100_000;
const MAX_DENSE_ROWS: usize = 500_000;
const MAX_DENSE_INPUT: usize = 8 * 1024 * 1024;
pub(super) const MAX_NODAL_ROWS: usize = 16_384;
pub(super) const NODAL_BANDS: usize = 16;
pub(super) const MAX_NODAL_POLYGONS: usize = 131_072;
pub(super) const MAX_OUTPUT: usize = 16 * 1024 * 1024;

#[derive(Debug, Deserialize)]
#[serde(tag = "op", deny_unknown_fields, rename_all = "lowercase")]
pub(super) enum Command {
    Capabilities {},
    Begin { figure: Figure },
    Chunk { seq: usize, bytes: usize },
    Cancel {},
    Finish {},
}

#[derive(Debug, PartialEq, Eq, Deserialize, Serialize, Clone, Copy)]
#[serde(rename_all = "kebab-case")]
pub(super) enum Kind {
    Polyline2d,
    Segments2d,
    Triangles2dScalar,
    Triangles2dVertexScalar,
}

#[derive(Debug, Deserialize, Serialize, Clone, Copy)]
#[serde(rename_all = "kebab-case")]
enum Profile {
    DensePolylineV1,
}

#[derive(Debug, Deserialize, Serialize, Clone, Copy)]
#[serde(rename_all = "lowercase")]
pub(super) enum Format {
    Svg,
    Pdf,
}

impl Format {
    pub(super) fn media_type(self) -> &'static str {
        match self {
            Self::Svg => "image/svg+xml",
            Self::Pdf => "application/pdf",
        }
    }
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Figure {
    pub version: u8,
    pub kind: Kind,
    pub format: Format,
    pub size_pt: [f64; 2],
    pub x_range: [f64; 2],
    pub y_range: [f64; 2],
    pub x_unit: String,
    pub y_unit: String,
    pub rows: usize,
    pub sha256: String,
    #[serde(default, skip_serializing_if = "Option::is_none", deserialize_with = "non_null")]
    profile: Option<Profile>,
    #[serde(default, skip_serializing_if = "Option::is_none", deserialize_with = "non_null")]
    pub value_range: Option<[f64; 2]>,
    #[serde(default, skip_serializing_if = "Option::is_none", deserialize_with = "non_null")]
    pub value_unit: Option<String>,
}

fn non_null<'de, T: Deserialize<'de>, D: serde::Deserializer<'de>>(de: D) -> std::result::Result<Option<T>, D::Error> {
    T::deserialize(de).map(Some)
}

fn range_ok([min, max]: [f64; 2]) -> bool {
    min.is_finite() && max.is_finite() && min < max && (max - min).is_finite()
}

fn unit_ok(s: &str) -> bool {
    (1..=24).contains(&s.len()) && s.chars().all(|c| c.is_ascii_alphanumeric() || "/.*^()%_-µΩ°·²³−".contains(c))
}

impl Figure {
    pub(super) fn row_bytes(&self) -> usize {
        let columns = match self.kind {
            Kind::Polyline2d => 2,
            Kind::Segments2d => 4,
            Kind::Triangles2dScalar => 7,
            Kind::Triangles2dVertexScalar => 9,
        };
        columns * 8
    }

    pub(super) fn validate(&self) -> Result<()> {
        if self.version != 1 {
            return err("VERSION", "expected figure version 1");
        }
        let [w, h] = self.size_pt;
        if !(144.0..=4096.0).contains(&w) || !(96.0..=4096.0).contains(&h) {
            return err("SIZE", "page must be 144..4096 by 96..4096 pt");
        }
        if !range_ok(self.x_range) || !range_ok(self.y_range) {
            return err("RANGE", "expected increasing finite x/y bounds with finite span");
        }
        if !unit_ok(&self.x_unit) || !unit_ok(&self.y_unit) {
            return err("UNIT", "invalid x/y unit");
        }
        match (self.kind, self.value_range, self.value_unit.as_deref()) {
            (Kind::Triangles2dScalar | Kind::Triangles2dVertexScalar, Some(r), Some(u))
                if range_ok(r) && unit_ok(u) => {}
            (Kind::Polyline2d | Kind::Segments2d, None, None) => {}
            _ => {
                return err(
                    "VALUE_SCALE",
                    "triangles require a finite increasing valueRange and valueUnit; other kinds forbid them",
                )
            }
        }
        if self.sha256.len() != 64 || !self.sha256.bytes().all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c)) {
            return err("DIGEST", "sha256 must contain 64 lowercase hexadecimal digits");
        }
        if self.kind == Kind::Triangles2dVertexScalar && (w < 240.0 || h < 144.0) {
            return err("SIZE", "nodal bands require a page at least 240 by 144 pt");
        }
        if self.kind == Kind::Triangles2dVertexScalar {
            super::axes::plot(self)?;
        }
        if self.kind == Kind::Triangles2dVertexScalar && self.rows > MAX_NODAL_ROWS {
            return err("BUDGET", "nodal triangle row ceiling exceeded");
        }
        let (row_limit, byte_limit) = match (self.kind, self.profile) {
            (Kind::Polyline2d, Some(Profile::DensePolylineV1)) => (MAX_DENSE_ROWS, MAX_DENSE_INPUT),
            (_, None) => (MAX_ROWS, MAX_INPUT),
            _ => return err("PROFILE", "dense-polyline-v1 is only supported by polyline2d"),
        };
        let min = if self.kind == Kind::Polyline2d { 2 } else { 1 };
        if !(min..=row_limit).contains(&self.rows) || self.rows > byte_limit / self.row_bytes() {
            return err("BUDGET", "invalid row count or input byte budget exceeded");
        }
        Ok(())
    }
}

pub(super) fn capabilities() -> Value {
    json!({"ok":true,"protocol":"mathdraw.figure-stream","version":1,"encoding":"f64le",
        "kinds":[Kind::Polyline2d,Kind::Segments2d,Kind::Triangles2dScalar,Kind::Triangles2dVertexScalar],"formats":[Format::Svg, Format::Pdf],
        "densePolyline":{"profile":Profile::DensePolylineV1,"maxRows":MAX_DENSE_ROWS,"maxInputBytes":MAX_DENSE_INPUT},
        "vertexScalar":{"bands":NODAL_BANDS,"maxRows":MAX_NODAL_ROWS,"maxPolygons":MAX_NODAL_POLYGONS,"minSizePt":[240,144],"equalAspectForSameUnits":true},
        "limits":{"maxControlBytes":MAX_CONTROL,"maxChunkBytes":MAX_CHUNK,"maxInputBytes":MAX_INPUT,
        "maxRows":MAX_ROWS,"maxOutputBytes":MAX_OUTPUT,"maxInFlight":1}})
}

pub(super) fn unit_position(x: f64, [a, b]: [f64; 2]) -> Result<f64> {
    if !x.is_finite() {
        return err("NONFINITE", "sample is NaN or infinite");
    }
    if !(a..=b).contains(&x) {
        return err("OUT_OF_RANGE", "sample is outside its declared display range");
    }
    Ok((x - a) / (b - a))
}

pub(super) fn data_err(code: &'static str, message: impl ToString) -> ErrInfo {
    // Even fully JSON-escaped, 384 Unicode scalar values fit in one control frame.
    ErrInfo { code, message: message.to_string().chars().take(384).collect() }
}
