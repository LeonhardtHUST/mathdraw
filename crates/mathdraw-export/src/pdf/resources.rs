use libdeflater::{CompressionLvl, Compressor};
use pdf_writer::{Content, Filter, Name, Pdf, Rect, Ref};
use std::collections::BTreeMap;

use super::mesh_shading::{CoordBits, MeshShadingStream};

// A name lives in the content stream that uses it. Nested forms own their
// references, even when an image or graphics state is reused in another scope.
#[derive(Default)]
pub(super) struct Resources {
    pub(super) fonts: BTreeMap<String, Ref>,
    states: BTreeMap<String, Ref>,
    objects: BTreeMap<String, Ref>,
    shadings: BTreeMap<String, Ref>,
}

impl Resources {
    fn write(&self, mut res: pdf_writer::writers::Resources<'_>) {
        if !self.fonts.is_empty() {
            let mut fonts = res.fonts();
            for (name, &id) in &self.fonts {
                fonts.pair(Name(name.as_bytes()), id);
            }
        }
        if !self.states.is_empty() {
            let mut states = res.ext_g_states();
            for (name, &id) in &self.states {
                states.pair(Name(name.as_bytes()), id);
            }
        }
        if !self.objects.is_empty() {
            let mut objects = res.x_objects();
            for (name, &id) in &self.objects {
                objects.pair(Name(name.as_bytes()), id);
            }
        }
        if !self.shadings.is_empty() {
            let mut shadings = res.shadings();
            for (name, &id) in &self.shadings {
                shadings.pair(Name(name.as_bytes()), id);
            }
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum FormKind {
    Plain,
    Isolated,
}

struct FormXObjEntry {
    kind: FormKind,
    resources: Resources,
    obj_ref: Ref,
    bbox: Rect,
    stream: Vec<u8>,
}

struct ImageXObjEntry {
    name: String,
    obj_ref: Ref,
    width: u32,
    height: u32,
    interpolate: bool,
    rgb: Vec<u8>,
    mask: Option<(Ref, Vec<u8>)>,
}

struct ShadingEntry {
    obj_ref: Ref,
    data: MeshShadingStream,
}

pub(super) struct PdfRenderCtx {
    pub(super) flate: Flate,
    pub(super) text: super::text::TextPlan,
    pub(super) resources: Resources,
    pub(super) failure: Option<super::PdfError>,
    next_id: i32,
    alpha_map: BTreeMap<(u32, u32), (String, Ref)>,
    xobjects: Vec<FormXObjEntry>,
    images: Vec<ImageXObjEntry>,
    shadings: Vec<ShadingEntry>,
    pub(super) anti_seam_bevel_pt: f32,
    pub(super) max_visibility_memory_bytes: usize,
    pub(super) coord_bits: CoordBits,
}

impl PdfRenderCtx {
    pub(super) fn new(first_dynamic_id: i32) -> Self {
        Self {
            next_id: first_dynamic_id,
            flate: Flate::new(),
            text: Default::default(),
            resources: Resources::default(),
            failure: None,
            alpha_map: BTreeMap::new(),
            xobjects: Vec::new(),
            images: Vec::new(),
            shadings: Vec::new(),
            anti_seam_bevel_pt: mathdraw_core::TuningSpec::default().anti_seam_bevel_pt,
            max_visibility_memory_bytes: mathdraw_core::TuningSpec::default().max_visibility_memory_bytes,
            coord_bits: CoordBits::DEFAULT,
        }
    }

    pub(super) fn shading_count(&self) -> usize {
        self.shadings.len()
    }

    pub(super) fn alloc_ref(&mut self) -> Ref {
        let id = Ref::new(self.next_id);
        self.next_id += 1;
        id
    }

    pub(super) fn gs_name_for(&mut self, alpha: f32) -> String {
        self.paint_state(alpha, alpha)
    }

    pub(super) fn paint_state(&mut self, fill: f32, stroke: f32) -> String {
        let bits = |a: f32| a.clamp(0., 1.).to_bits();
        let key = (bits(fill), bits(stroke));
        let (name, id) = if let Some(state) = self.alpha_map.get(&key) {
            state.clone()
        } else {
            let state = (format!("GS{}_{}", key.0, key.1), self.alloc_ref());
            self.alpha_map.insert(key, state.clone());
            state
        };
        self.resources.states.insert(name.clone(), id);
        name
    }

    pub(super) fn form(&mut self, bbox: Rect, kind: FormKind, draw: impl FnOnce(&mut Content, &mut Self)) -> String {
        let parent = std::mem::take(&mut self.resources);
        let mut content = Content::new();
        draw(&mut content, self);
        let resources = std::mem::replace(&mut self.resources, parent);
        let name = format!("XO{}", self.xobjects.len());
        let obj_ref = self.alloc_ref();
        self.resources.objects.insert(name.clone(), obj_ref);
        self.xobjects.push(FormXObjEntry { kind, resources, obj_ref, bbox, stream: content.finish() });
        name
    }

    pub(super) fn register_image(
        &mut self,
        width: u32,
        height: u32,
        rgb: &[u8],
        alpha: &[u8],
        interpolate: bool,
    ) -> String {
        if let Some(im) = self.images.iter().find(|i| {
            i.width == width
                && i.height == height
                && i.interpolate == interpolate
                && i.rgb == rgb
                && i.mask.as_ref().map_or_else(|| alpha.iter().all(|a| *a == 255), |(_, m)| m == alpha)
        }) {
            self.resources.objects.insert(im.name.clone(), im.obj_ref);
            return im.name.clone();
        }
        let name = format!("IM{}", self.images.len());
        let obj_ref = self.alloc_ref();
        let mask = alpha.iter().any(|a| *a != 255).then(|| (self.alloc_ref(), alpha.to_vec()));
        self.resources.objects.insert(name.clone(), obj_ref);
        self.images.push(ImageXObjEntry {
            interpolate,
            mask,
            name: name.clone(),
            obj_ref,
            width,
            height,
            rgb: rgb.to_vec(),
        });
        name
    }

    pub(super) fn register_shading(&mut self, data: MeshShadingStream) -> String {
        let name = format!("SH{}", self.shadings.len());
        let obj_ref = self.alloc_ref();
        self.resources.shadings.insert(name.clone(), obj_ref);
        self.shadings.push(ShadingEntry { obj_ref, data });
        name
    }
}

pub(super) fn write_page_resources(
    pdf: &mut Pdf,
    page_id: Ref,
    pages_id: Ref,
    content_id: Ref,
    page_rect: Rect,
    ctx: &PdfRenderCtx,
) {
    let mut page = pdf.page(page_id);
    page.parent(pages_id);
    page.media_box(page_rect);
    page.contents(content_id);
    ctx.resources.write(page.resources());
}

pub(super) fn write_pdf_indirect_objects(pdf: &mut Pdf, ctx: &mut PdfRenderCtx) -> Result<(), super::PdfError> {
    for (&(fill, stroke), (_, gs_ref)) in &ctx.alpha_map {
        let mut gs = pdf.ext_graphics(*gs_ref);
        gs.non_stroking_alpha(f32::from_bits(fill));
        gs.stroking_alpha(f32::from_bits(stroke));
    }
    for sh in &ctx.shadings {
        write_mesh_shading(pdf, sh.obj_ref, &sh.data, &mut ctx.flate)?;
    }
    for im in &ctx.images {
        if let Some((id, alpha)) = &im.mask {
            let bytes = ctx.flate.compress(alpha)?;
            let mut mask = pdf.image_xobject(*id, bytes);
            mask.interpolate(im.interpolate);
            mask.filter(Filter::FlateDecode);
            mask.width(im.width as i32);
            mask.height(im.height as i32);
            mask.color_space().device_gray();
            mask.bits_per_component(8);
        }
        let img_z = ctx.flate.compress(&im.rgb)?;
        let mut img = pdf.image_xobject(im.obj_ref, img_z);
        if let Some((id, _)) = &im.mask {
            img.s_mask(*id);
        }
        img.interpolate(im.interpolate);
        img.filter(Filter::FlateDecode);
        img.width(im.width as i32);
        img.height(im.height as i32);
        img.color_space().device_rgb();
        img.bits_per_component(8);
    }
    for xo in &ctx.xobjects {
        let xo_z = ctx.flate.compress(&xo.stream)?;
        let mut form = pdf.form_xobject(xo.obj_ref, xo_z);
        form.filter(Filter::FlateDecode);
        form.bbox(xo.bbox);
        if xo.kind == FormKind::Isolated {
            form.group().transparency().isolated(true);
        }
        xo.resources.write(form.resources());
    }
    Ok(())
}

// The PDF writer already owns complete streams. Reuse one compressor and
// one output buffer for the document, including fonts, images and forms.
pub(super) struct Flate {
    encoder: Compressor,
    buffer: Vec<u8>,
}

impl Flate {
    fn new() -> Self {
        Self { encoder: Compressor::new(CompressionLvl::best()), buffer: Vec::new() }
    }

    pub(super) fn compress(&mut self, raw: &[u8]) -> Result<&[u8], super::PdfError> {
        let size = self.encoder.zlib_compress_bound(raw.len());
        self.buffer.clear();
        self.buffer.try_reserve(size).map_err(|e| super::PdfError("PDF_COMPRESSION", e.to_string()))?;
        self.buffer.resize(size, 0);
        let n = self
            .encoder
            .zlib_compress(raw, &mut self.buffer)
            .map_err(|e| super::PdfError("PDF_COMPRESSION", e.to_string()))?;
        Ok(&self.buffer[..n])
    }
}

/// Writes a compressed Type 4 shading dictionary and its mesh data.
fn write_mesh_shading(
    pdf: &mut Pdf,
    shading_ref: Ref,
    data: &MeshShadingStream,
    flate: &mut Flate,
) -> Result<(), super::PdfError> {
    let compressed = flate.compress(&data.bytes)?;
    let mut stream = pdf.stream(shading_ref, compressed);
    stream.filter(Filter::FlateDecode);
    stream.pair(Name(b"ShadingType"), 4i32);
    stream.pair(Name(b"ColorSpace"), Name(b"DeviceRGB"));
    stream.pair(Name(b"BitsPerCoordinate"), data.bits_per_coord as i32);
    stream.pair(Name(b"BitsPerComponent"), 8i32);
    stream.pair(Name(b"BitsPerFlag"), 8i32);

    let [xmin, xmax, ymin, ymax] = data.decode_f32;
    let decode_vals = [xmin, xmax, ymin, ymax, 0.0, 1.0, 0.0, 1.0, 0.0, 1.0];
    let mut decode = stream.insert(Name(b"Decode")).array();
    for v in decode_vals {
        decode.item(v);
    }
    Ok(())
}
