# ZIP64 WASM 압축 모듈 설계 문서

## 1. 개요

### 1.1 문제 정의
현재 PonsWarp는 다중 파일 전송 시 `fflate` JavaScript 라이브러리를 사용하여 ZIP 압축을 수행합니다. 그러나 **4GB 이상의 파일 전송 시 "Damaged ZIP archive" 오류**가 발생합니다.

**근본 원인:**
- 표준 ZIP 포맷은 4GB(2^32 bytes) 크기 제한이 있음
- `fflate`는 ZIP64 확장을 완전히 지원하지 않음
- Central Directory 및 Local File Header의 오프셋/크기 필드가 32비트로 제한됨

### 1.2 해결 방안
Rust/WASM 기반 ZIP64 스트리밍 압축 모듈을 `pons-core-wasm`에 추가하여:
- **ZIP64 확장 포맷** 완전 지원 (16 Exabyte까지)
- **스트리밍 압축** 유지 (메모리 효율성)
- **DEFLATE 압축** 지원 (호환성)
- **네이티브 성능** 확보 (WASM 최적화)

---

## 2. 아키텍처

### 2.1 모듈 구조

```
pons-core-wasm/src/
├── lib.rs              # 모듈 진입점 (zip64 추가)
├── crc32.rs            # CRC32 계산 (기존)
├── packet.rs           # 패킷 인코딩 (기존)
├── chunk_pool.rs       # 청크 풀 (기존)
├── crypto/             # 암호화 모듈 (기존)
│   ├── mod.rs
│   ├── aes_gcm.rs
│   └── kdf.rs
└── zip64/              # 🆕 ZIP64 스트리밍 모듈
    ├── mod.rs          # 모듈 정의
    ├── constants.rs    # ZIP 상수 정의
    ├── structures.rs   # ZIP 구조체 (Local/Central Header, EOCD64)
    ├── deflate.rs      # DEFLATE 압축 (miniz_oxide 래퍼)
    └── stream.rs       # 스트리밍 ZIP 생성기
```

### 2.2 데이터 흐름

```
┌─────────────────────────────────────────────────────────────────────┐
│                        Sender Worker                                 │
├─────────────────────────────────────────────────────────────────────┤
│                                                                      │
│  ┌──────────┐    ┌──────────────┐    ┌──────────────┐              │
│  │  File 1  │───▶│              │    │              │              │
│  └──────────┘    │              │    │              │              │
│  ┌──────────┐    │  Zip64Stream │───▶│ PacketEncoder│───▶ WebRTC   │
│  │  File 2  │───▶│    (WASM)    │    │    (WASM)    │              │
│  └──────────┘    │              │    │              │              │
│  ┌──────────┐    │              │    │              │              │
│  │  File N  │───▶│              │    │              │              │
│  └──────────┘    └──────────────┘    └──────────────┘              │
│                                                                      │
│  [스트리밍 압축]     [ZIP64 생성]      [패킷 인코딩]                  │
└─────────────────────────────────────────────────────────────────────┘
```

---

## 3. ZIP64 포맷 명세

### 3.1 ZIP64 vs 표준 ZIP

| 항목 | 표준 ZIP | ZIP64 |
|------|----------|-------|
| 최대 파일 크기 | 4 GB | 16 EB |
| 최대 아카이브 크기 | 4 GB | 16 EB |
| 최대 파일 개수 | 65,535 | 2^64 |
| Local Header 크기 필드 | 32-bit | 64-bit (Extra Field) |
| Central Directory 오프셋 | 32-bit | 64-bit (EOCD64) |

### 3.2 ZIP64 구조

```
┌─────────────────────────────────────────────────────────────────┐
│                         ZIP64 Archive                            │
├─────────────────────────────────────────────────────────────────┤
│                                                                  │
│  ┌─────────────────────────────────────────────────────────┐    │
│  │ Local File Header 1 + ZIP64 Extra Field                 │    │
│  │ [Compressed Data 1]                                     │    │
│  ├─────────────────────────────────────────────────────────┤    │
│  │ Local File Header 2 + ZIP64 Extra Field                 │    │
│  │ [Compressed Data 2]                                     │    │
│  ├─────────────────────────────────────────────────────────┤    │
│  │ ...                                                     │    │
│  ├─────────────────────────────────────────────────────────┤    │
│  │ Central Directory Header 1 + ZIP64 Extra Field          │    │
│  │ Central Directory Header 2 + ZIP64 Extra Field          │    │
│  │ ...                                                     │    │
│  ├─────────────────────────────────────────────────────────┤    │
│  │ ZIP64 End of Central Directory Record (EOCD64)          │    │
│  ├─────────────────────────────────────────────────────────┤    │
│  │ ZIP64 End of Central Directory Locator                  │    │
│  ├─────────────────────────────────────────────────────────┤    │
│  │ End of Central Directory Record (EOCD)                  │    │
│  └─────────────────────────────────────────────────────────┘    │
│                                                                  │
└─────────────────────────────────────────────────────────────────┘
```

### 3.3 ZIP64 Extra Field 구조

```rust
// ZIP64 Extended Information Extra Field (0x0001)
struct Zip64ExtraField {
    header_id: u16,           // 0x0001
    data_size: u16,           // 가변 (8, 16, 24, 28)
    uncompressed_size: u64,   // 원본 크기 (선택)
    compressed_size: u64,     // 압축 크기 (선택)
    local_header_offset: u64, // 로컬 헤더 오프셋 (선택)
    disk_number: u32,         // 디스크 번호 (선택)
}
```

---

## 4. API 설계

### 4.1 Rust API (WASM Export)

```rust
/// ZIP64 스트리밍 압축기
#[wasm_bindgen]
pub struct Zip64Stream {
    entries: Vec<FileEntry>,
    current_offset: u64,
    compression_level: u8,
    deflate_state: Option<DeflateState>,
    output_buffer: Vec<u8>,
}

#[wasm_bindgen]
impl Zip64Stream {
    /// 새 ZIP64 스트림 생성
    #[wasm_bindgen(constructor)]
    pub fn new(compression_level: u8) -> Self;

    /// 파일 시작 (Local File Header 생성)
    /// Returns: Local File Header 바이트
    pub fn begin_file(&mut self, path: &str, uncompressed_size: u64) -> Vec<u8>;

    /// 파일 데이터 청크 압축
    /// Returns: 압축된 데이터 청크
    pub fn compress_chunk(&mut self, data: &[u8]) -> Vec<u8>;

    /// 파일 종료 (Data Descriptor 생성)
    /// Returns: Data Descriptor 바이트 (선택적)
    pub fn end_file(&mut self) -> Vec<u8>;

    /// ZIP 아카이브 종료 (Central Directory + EOCD64 생성)
    /// Returns: Central Directory + EOCD 바이트
    pub fn finalize(&mut self) -> Vec<u8>;

    /// 현재까지 출력된 총 바이트 수
    #[wasm_bindgen(getter)]
    pub fn total_output_bytes(&self) -> u64;

    /// 현재까지 입력된 총 바이트 수
    #[wasm_bindgen(getter)]
    pub fn total_input_bytes(&self) -> u64;

    /// 상태 리셋
    pub fn reset(&mut self);
}
```

### 4.2 TypeScript 사용 예시

```typescript
import init, { Zip64Stream } from 'pons-core-wasm';

// WASM 초기화
await init();

// ZIP64 스트림 생성 (압축 레벨 6)
const zipStream = new Zip64Stream(6);

// 파일 1 시작
const header1 = zipStream.begin_file('documents/report.pdf', file1.size);
outputQueue.push(header1);

// 파일 1 데이터 스트리밍 압축
const reader1 = file1.stream().getReader();
while (true) {
  const { done, value } = await reader1.read();
  if (done) break;
  const compressed = zipStream.compress_chunk(value);
  outputQueue.push(compressed);
}

// 파일 1 종료
const descriptor1 = zipStream.end_file();
outputQueue.push(descriptor1);

// 파일 2, 3, ... 반복

// ZIP 아카이브 종료
const footer = zipStream.finalize();
outputQueue.push(footer);
```

---

## 5. 구현 세부사항

### 5.1 의존성 (Cargo.toml)

```toml
[dependencies]
wasm-bindgen = "0.2"
js-sys = "0.3"
miniz_oxide = "0.8"  # 🆕 DEFLATE 압축
```

### 5.2 핵심 구조체

```rust
// src/zip64/structures.rs

/// 파일 엔트리 메타데이터 (Central Directory 생성용)
pub struct FileEntry {
    pub path: String,
    pub local_header_offset: u64,
    pub compressed_size: u64,
    pub uncompressed_size: u64,
    pub crc32: u32,
    pub compression_method: u16,
    pub last_mod_time: u16,
    pub last_mod_date: u16,
}

/// Local File Header (30 bytes + filename + extra field)
pub struct LocalFileHeader {
    pub signature: u32,           // 0x04034b50
    pub version_needed: u16,      // 45 (ZIP64)
    pub flags: u16,               // 0x0008 (Data Descriptor 사용)
    pub compression_method: u16,  // 8 (DEFLATE)
    pub last_mod_time: u16,
    pub last_mod_date: u16,
    pub crc32: u32,               // 0 (Data Descriptor에서 설정)
    pub compressed_size: u32,     // 0xFFFFFFFF (ZIP64)
    pub uncompressed_size: u32,   // 0xFFFFFFFF (ZIP64)
    pub filename_length: u16,
    pub extra_field_length: u16,
    // filename: [u8]
    // extra_field: Zip64ExtraField
}

/// ZIP64 Data Descriptor (24 bytes)
pub struct Zip64DataDescriptor {
    pub signature: u32,           // 0x08074b50
    pub crc32: u32,
    pub compressed_size: u64,
    pub uncompressed_size: u64,
}
```

### 5.3 DEFLATE 압축 전략

```rust
// src/zip64/deflate.rs

use miniz_oxide::deflate::{CompressionLevel, compress_to_vec};
use miniz_oxide::deflate::core::{CompressorOxide, TDEFLFlush, TDEFLStatus};

pub struct DeflateState {
    compressor: CompressorOxide,
    crc_hasher: Crc32Hasher,
    total_in: u64,
    total_out: u64,
}

impl DeflateState {
    pub fn new(level: u8) -> Self {
        let flags = match level {
            0 => 0,
            1..=3 => miniz_oxide::deflate::core::TDEFL_GREEDY_PARSING_FLAG,
            4..=6 => 0,
            _ => miniz_oxide::deflate::core::TDEFL_RLE_MATCHES,
        };
        
        Self {
            compressor: CompressorOxide::new(flags | (level as u32) << 8),
            crc_hasher: Crc32Hasher::new(),
            total_in: 0,
            total_out: 0,
        }
    }

    /// 청크 압축 (스트리밍)
    pub fn compress(&mut self, input: &[u8], flush: bool) -> Vec<u8> {
        self.crc_hasher.update(input);
        self.total_in += input.len() as u64;
        
        let flush_mode = if flush {
            TDEFLFlush::Finish
        } else {
            TDEFLFlush::None
        };
        
        let mut output = vec![0u8; input.len() + 1024];
        let (status, in_consumed, out_produced) = 
            self.compressor.compress(input, &mut output, flush_mode);
        
        output.truncate(out_produced);
        self.total_out += out_produced as u64;
        output
    }

    pub fn crc32(&self) -> u32 {
        self.crc_hasher.finalize()
    }

    pub fn reset(&mut self) {
        self.compressor = CompressorOxide::new(self.compressor.flags());
        self.crc_hasher.reset();
        self.total_in = 0;
        self.total_out = 0;
    }
}
```

---

## 6. Worker 통합

### 6.1 file-sender.worker.ts 수정

```typescript
// 기존 fflate import 제거
// const { Zip } = await import('fflate');

// WASM ZIP64 사용
import init, { PacketEncoder, CryptoSession, Zip64Stream } from 'pons-core-wasm';

let zip64Stream: Zip64Stream | null = null;

async function initZipStream() {
  // 🆕 WASM ZIP64 스트림 초기화
  zip64Stream = new Zip64Stream(6); // 압축 레벨 6
  
  const zipDataQueue: Uint8Array[] = [];
  let resolveDataAvailable: (() => void) | null = null;
  let zipFinalized = false;

  const processFilesAsync = async () => {
    for (let i = 0; i < state.files.length; i++) {
      if (!isTransferActive) break;

      const file = state.files[i];
      const filePath = state.manifest?.files?.[i]?.path || file.name;

      // 🆕 파일 시작 (Local File Header)
      const header = zip64Stream!.begin_file(filePath, BigInt(file.size));
      pushToQueue(header);

      // 파일 데이터 스트리밍 압축
      const reader = file.stream().getReader();
      try {
        while (true) {
          // 백프레셔 체크
          if (currentZipQueueSize > ZIP_QUEUE_HIGH_WATER_MARK) {
            isZipPaused = true;
            await new Promise<void>(resolve => { resolveZipResume = resolve; });
            isZipPaused = false;
          }

          const { done, value } = await reader.read();
          if (done) break;

          zipSourceBytesRead += value.length;
          
          // 🆕 WASM 압축
          const compressed = zip64Stream!.compress_chunk(value);
          if (compressed.length > 0) {
            pushToQueue(compressed);
          }
        }
      } finally {
        reader.releaseLock();
      }

      // 🆕 파일 종료 (Data Descriptor)
      const descriptor = zip64Stream!.end_file();
      if (descriptor.length > 0) {
        pushToQueue(descriptor);
      }
    }

    // 🆕 ZIP 아카이브 종료 (Central Directory + EOCD64)
    if (isTransferActive) {
      const footer = zip64Stream!.finalize();
      pushToQueue(footer);
      zipFinalized = true;
    }
  };

  // ReadableStream 생성 (기존 로직 유지)
  state.zipStream = new ReadableStream({ /* ... */ });
  state.zipReader = state.zipStream.getReader();
  
  processFilesAsync();
}
```

---

## 7. 버전 및 배포

### 7.1 버전 업데이트

| 파일 | 현재 버전 | 새 버전 |
|------|-----------|---------|
| `pons-core-wasm/pkg/package.json` | 0.2.4 | **0.2.5** |
| `ponswarp/package.json` (의존성) | ^0.2.2 | **^0.2.5** |

### 7.2 빌드 및 배포 절차

```bash
# 1. WASM 빌드
cd pons-core-wasm
./build.sh

# 2. 버전 업데이트 (pkg/package.json)
# version: "0.2.5"

# 3. npm 배포
cd pkg
npm publish

# 4. ponswarp 의존성 업데이트
cd ../ponswarp
pnpm update pons-core-wasm@0.2.5
```

### 7.3 Changelog (v0.2.5)

```markdown
## [0.2.5] - 2024-12-05

### Added
- ZIP64 스트리밍 압축 모듈 (`Zip64Stream`)
  - 4GB 이상 파일/아카이브 지원
  - DEFLATE 압축 (miniz_oxide)
  - 스트리밍 API (메모리 효율적)
  - ZIP64 Extended Information Extra Field
  - ZIP64 End of Central Directory Record

### Changed
- `file-sender.worker.ts`: fflate → WASM Zip64Stream 마이그레이션

### Fixed
- 4GB 이상 다중 파일 전송 시 "Damaged ZIP archive" 오류 해결
```

---

## 8. 테스트 계획

### 8.1 단위 테스트 (Rust)

```rust
#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_zip64_small_file() {
        let mut stream = Zip64Stream::new(6);
        let header = stream.begin_file("test.txt", 100);
        let compressed = stream.compress_chunk(b"Hello, World!");
        let descriptor = stream.end_file();
        let footer = stream.finalize();
        
        // ZIP 구조 검증
        assert_eq!(&header[0..4], &[0x50, 0x4b, 0x03, 0x04]); // Local Header Signature
    }

    #[test]
    fn test_zip64_large_file_simulation() {
        let mut stream = Zip64Stream::new(6);
        stream.begin_file("large.bin", 5_000_000_000); // 5GB
        
        // 청크 단위 압축 시뮬레이션
        let chunk = vec![0u8; 64 * 1024];
        for _ in 0..1000 {
            stream.compress_chunk(&chunk);
        }
        
        stream.end_file();
        let footer = stream.finalize();
        
        // ZIP64 EOCD 검증
        assert!(footer.windows(4).any(|w| w == [0x50, 0x4b, 0x06, 0x06])); // EOCD64 Signature
    }
}
```

### 8.2 통합 테스트 (브라우저)

1. **소형 파일 테스트**: 100MB × 3 파일 → ZIP 생성 → 압축 해제 검증
2. **대형 파일 테스트**: 2GB × 3 파일 (6GB 총합) → ZIP 생성 → 압축 해제 검증
3. **초대형 파일 테스트**: 5GB × 2 파일 (10GB 총합) → ZIP 생성 → 압축 해제 검증
4. **호환성 테스트**: 생성된 ZIP을 7-Zip, WinRAR, macOS Archive Utility로 열기

---

## 9. 리스크 및 대응

| 리스크 | 영향 | 대응 방안 |
|--------|------|-----------|
| WASM 번들 크기 증가 | 초기 로딩 시간 | miniz_oxide는 ~50KB, 허용 범위 |
| 압축 성능 저하 | 전송 속도 | 압축 레벨 조정 가능 (0-9) |
| 브라우저 호환성 | 일부 브라우저 | WASM 지원 브라우저만 타겟 (이미 전제) |
| 메모리 사용량 | OOM 가능성 | 스트리밍 설계로 최소화 |

---

## 10. 구현 완료 상태

### 10.1 완료된 작업

| 단계 | 작업 | 상태 |
|------|------|------|
| 1 | Rust ZIP64 모듈 구현 | ✅ 완료 |
| 2 | WASM 빌드 및 테스트 | ✅ 완료 (19 tests passed) |
| 3 | Worker 통합 | ✅ 완료 |
| 4 | 버전 업데이트 (0.2.5) | ✅ 완료 |
| 5 | npm 배포 | ⏳ 대기 |

### 10.2 생성된 파일

```
pons-core-wasm/src/zip64/
├── mod.rs          # 모듈 정의
├── constants.rs    # ZIP 상수 (시그니처, 플래그 등)
├── structures.rs   # ZIP 구조체 빌더 (Local/Central Header, EOCD64)
├── deflate.rs      # DEFLATE 압축 (miniz_oxide 래퍼)
└── stream.rs       # Zip64Stream WASM export
```

### 10.3 WASM 번들 크기

- **pons_core_wasm_bg.wasm**: 75KB (miniz_oxide 포함)

### 10.4 npm 배포 명령어

```bash
cd pons-core-wasm/pkg
npm publish
```

### 10.5 ponswarp 의존성 업데이트

```bash
cd ponswarp
pnpm update pons-core-wasm@0.2.5
```
