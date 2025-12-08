mod crc32;
mod packet;
mod chunk_pool;
mod reordering_buffer;
mod zero_copy_pool;
mod benchmark;
mod merkle_tree;
mod file_signature;
pub mod crypto;
pub mod zip64;
pub mod fec;
pub mod compression;

pub use crc32::*;
pub use packet::*;
pub use chunk_pool::*;
pub use reordering_buffer::*;
pub use zero_copy_pool::*;
pub use benchmark::*;
pub use crypto::*;
pub use zip64::Zip64Stream;
pub use fec::*;
pub use merkle_tree::*;
pub use file_signature::*;
pub use compression::*;

use wasm_bindgen::prelude::*;

#[wasm_bindgen(start)]
pub fn init() {
    // WASM 모듈 초기화
}
