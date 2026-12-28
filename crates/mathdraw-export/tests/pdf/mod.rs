//! Read the actual page and Form streams written by the PDF exporter.
use flate2::read::ZlibDecoder;
use std::io::Read;

pub fn find_subslice(haystack: &[u8], needle: &[u8], from: usize) -> Option<usize> {
    haystack[from..].windows(needle.len()).position(|w| w == needle).map(|p| p + from)
}

pub fn page_ops(pdf: &[u8]) -> String {
    content(pdf, "/Contents")
}

// Names are unique across all scopes in one MathDraw export.
pub fn content(pdf: &[u8], key: &str) -> String {
    let entry = format!("{key} ");
    let start = find_subslice(pdf, entry.as_bytes(), 0).unwrap() + entry.len();
    let end = find_subslice(pdf, b" 0 R", start).unwrap();
    let id = std::str::from_utf8(&pdf[start..end]).unwrap().parse::<usize>().unwrap();
    let object = find_subslice(pdf, format!("\n{id} 0 obj\n").as_bytes(), 0).unwrap();
    let stream = find_subslice(pdf, b"\nstream\n", object).unwrap() + 8;
    let mut ops = String::new();
    ZlibDecoder::new(&pdf[stream..]).read_to_string(&mut ops).unwrap();
    ops
}
