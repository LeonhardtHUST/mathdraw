//! Imported images share one RGB8/alpha contract across export formats.
use image::{ImageFormat, RgbaImage};
use mathdraw_core::{ProjectedRaster2D, RenderError};
use std::io::Cursor;

pub(crate) fn validate(image: &ProjectedRaster2D) -> Result<(), RenderError> {
    let pixels = (image.width as usize).checked_mul(image.height as usize);
    if image.width == 0
        || image.height == 0
        || pixels != Some(image.alpha.len())
        || pixels.and_then(|n| n.checked_mul(3)) != Some(image.rgb.len())
    {
        return Err(RenderError::InvalidRaster(format!(
            "{}x{} image has {} RGB bytes and {} alpha bytes",
            image.width,
            image.height,
            image.rgb.len(),
            image.alpha.len()
        )));
    }
    Ok(())
}

pub(crate) fn png(image: &ProjectedRaster2D) -> Result<Vec<u8>, RenderError> {
    validate(image)?;
    let bytes =
        image.alpha.len().checked_mul(4).ok_or_else(|| RenderError::InvalidRaster("RGBA size overflow".into()))?;
    let mut rgba = Vec::new();
    rgba.try_reserve_exact(bytes).map_err(|e| RenderError::InvalidRaster(e.to_string()))?;
    for (&[r, g, b], &alpha) in image.rgb.as_chunks::<3>().0.iter().zip(image.alpha.iter()) {
        rgba.extend_from_slice(&[r, g, b, alpha]);
    }
    let img = RgbaImage::from_raw(image.width, image.height, rgba)
        .ok_or_else(|| RenderError::InvalidRaster("invalid RGBA dimensions".into()))?;
    let mut buf = Cursor::new(Vec::new());
    img.write_to(&mut buf, ImageFormat::Png)
        .map_err(|e| RenderError::InvalidRaster(format!("PNG encode error: {e}")))?;
    Ok(buf.into_inner())
}
