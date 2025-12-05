mod crc32;
mod packet;
mod chunk_pool;
pub mod crypto;
pub mod zip64;

pub use crc32::*;
pub use packet::*;
pub use chunk_pool::*;
pub use crypto::*;
pub use zip64::Zip64Stream;

use wasm_bindgen::prelude::*;

#[wasm_bindgen(start)]
pub fn init() {
    // WASM 모듈 초기화
}
