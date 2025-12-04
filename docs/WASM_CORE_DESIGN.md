# PonsWarp WASM Core 설계 문서

## 1. 개요

### 1.1 목표
- Worker의 핵심 연산 로직을 Rust로 포팅하여 WASM으로 빌드
- 코드 난독화를 통한 핵심 알고리즘 보호
- 성능 최적화 (특히 CRC32, 패킷 처리)

### 1.2 설계 원칙
- **점진적 마이그레이션**: 전체를 한번에 바꾸지 않고 핵심 모듈만 Rust로 작성
- **Worker 호출 방식**: 기존 TypeScript Worker가 WASM 모듈을 호출하는 구조 유지
- **Zero-Copy 최적화**: JavaScript ↔ WASM 간 데이터 복사 최소화

---

## 2. 아키텍처

### 2.1 현재 구조 (Before)
```
┌─────────────────────────────────────────────────────┐
│                  Web Worker (TS)                    │
│  ┌───────────────────────────────────────────────┐  │
│  │  • ChunkPool (메모리 풀)                       │  │
│  │  • DoubleBuffer (더블 버퍼링)                  │  │
│  │  • CRC32 계산                                  │  │
│  │  • 패킷 생성 (createPacket)                   │  │
│  │  • ZIP 스트리밍 (fflate)                      │  │
│  └───────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────┘
```

### 2.2 목표 구조 (After)
```
┌─────────────────────────────────────────────────────┐
│                  Web Worker (TS)                    │
│  ┌───────────────────────────────────────────────┐  │
│  │  • 파일 I/O (File API, Stream)                │  │
│  │  • 상태 관리 (state)                          │  │
│  │  • 메시지 핸들링                              │  │
│  └───────────────────────────────────────────────┘  │
│                        │                            │
│                        ▼                            │
│  ┌───────────────────────────────────────────────┐  │
│  │           pons-core-wasm (Rust)               │  │
│  │  ┌─────────────────────────────────────────┐  │  │
│  │  │  • CRC32 계산 (고속)                    │  │  │
│  │  │  • 패킷 인코딩/디코딩                   │  │  │
│  │  │  • ChunkPool (메모리 풀)                │  │  │
│  │  │  • 버퍼 관리                            │  │  │
│  │  └─────────────────────────────────────────┘  │  │
│  └───────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────┘
```

---

## 3. WASM 모듈 설계

### 3.1 모듈 구조
```
pons-core-wasm/
├── Cargo.toml
├── src/
│   ├── lib.rs              # WASM 엔트리포인트
│   ├── crc32.rs            # CRC32 계산 (SIMD 최적화)
│   ├── packet.rs           # 패킷 인코딩/디코딩
│   ├── chunk_pool.rs       # 메모리 풀 관리
│   └── buffer.rs           # 버퍼 유틸리티
└── docs/
    └── WASM_CORE_DESIGN.md
```

### 3.2 핵심 API 설계

#### 3.2.1 CRC32 모듈
```rust
// crc32.rs
/// CRC32 체크섬 계산 (IEEE 802.3 polynomial)
#[wasm_bindgen]
pub fn calculate_crc32(data: &[u8]) -> u32;

/// 스트리밍 CRC32 (대용량 파일용)
#[wasm_bindgen]
pub struct Crc32Hasher {
    state: u32,
}

#[wasm_bindgen]
impl Crc32Hasher {
    pub fn new() -> Self;
    pub fn update(&mut self, data: &[u8]);
    pub fn finalize(&self) -> u32;
    pub fn reset(&mut self);
}
```

#### 3.2.2 패킷 모듈
```rust
// packet.rs
/// 송신 패킷 헤더 (22 bytes)
/// [0-1]   FileIndex (u16)
/// [2-5]   ChunkIndex (u32)
/// [6-13]  Offset (u64)
/// [14-17] Length (u32)
/// [18-21] Checksum (u32)

#[wasm_bindgen]
pub struct PacketEncoder {
    sequence: u32,
    total_bytes_sent: u64,
}

#[wasm_bindgen]
impl PacketEncoder {
    pub fn new() -> Self;
    
    /// 데이터를 패킷으로 인코딩 (헤더 + CRC32 + 데이터)
    /// 반환: 완성된 패킷 (ArrayBuffer)
    pub fn encode(&mut self, data: &[u8]) -> Vec<u8>;
    
    pub fn get_sequence(&self) -> u32;
    pub fn get_total_bytes(&self) -> u64;
    pub fn reset(&mut self);
}

#[wasm_bindgen]
pub struct PacketDecoder;

#[wasm_bindgen]
impl PacketDecoder {
    /// 패킷 헤더 파싱
    pub fn parse_header(packet: &[u8]) -> Option<PacketHeader>;
    
    /// 패킷 무결성 검증 (CRC32 체크)
    pub fn verify(packet: &[u8]) -> bool;
    
    /// 데이터 추출 (헤더 제외)
    pub fn extract_data(packet: &[u8]) -> Vec<u8>;
}

#[wasm_bindgen]
pub struct PacketHeader {
    pub file_index: u16,
    pub chunk_index: u32,
    pub offset: u64,
    pub length: u32,
    pub checksum: u32,
}
```

#### 3.2.3 ChunkPool 모듈
```rust
// chunk_pool.rs
#[wasm_bindgen]
pub struct ChunkPool {
    pool: Vec<Vec<u8>>,
    chunk_size: usize,
    max_pool_size: usize,
}

#[wasm_bindgen]
impl ChunkPool {
    pub fn new(chunk_size: usize, max_pool_size: usize) -> Self;
    
    /// 풀에서 버퍼 획득 (없으면 새로 할당)
    pub fn acquire(&mut self) -> Vec<u8>;
    
    /// 버퍼를 풀에 반환
    pub fn release(&mut self, buffer: Vec<u8>);
    
    /// 풀 초기화
    pub fn clear(&mut self);
    
    pub fn pool_size(&self) -> usize;
}
```

---

## 4. 빌드 및 난독화 파이프라인

### 4.1 빌드 도구
- **wasm-pack**: Rust → WASM 빌드
- **wasm-opt**: WASM 최적화 (Binaryen)
- **wasm-gc**: 미사용 코드 제거

### 4.2 난독화 전략
1. **Release 빌드**: `--release` 플래그로 디버그 심볼 제거
2. **LTO (Link Time Optimization)**: 인라이닝 및 코드 최적화
3. **wasm-opt**: `-O4` 최적화 + `--strip-debug`
4. **Symbol Mangling**: 함수명 난독화
5. **Custom Section 제거**: 메타데이터 스트립

### 4.3 Cargo.toml 설정
```toml
[package]
name = "pons-core-wasm"
version = "0.1.0"
edition = "2021"

[lib]
crate-type = ["cdylib", "rlib"]

[dependencies]
wasm-bindgen = "0.2"
js-sys = "0.3"
web-sys = { version = "0.3", features = ["console"] }

[profile.release]
opt-level = 3
lto = true
codegen-units = 1
panic = "abort"
strip = true

[profile.release.package."*"]
opt-level = 3
```

### 4.4 빌드 스크립트
```bash
#!/bin/bash
# build.sh

# 1. WASM 빌드
wasm-pack build --target web --release

# 2. 추가 최적화 및 난독화
wasm-opt pkg/pons_core_wasm_bg.wasm \
  -O4 \
  --strip-debug \
  --strip-producers \
  --strip-target-features \
  -o pkg/pons_core_wasm_bg.wasm

# 3. 미사용 코드 제거
wasm-gc pkg/pons_core_wasm_bg.wasm

echo "Build complete: pkg/pons_core_wasm_bg.wasm"
```

---

## 5. Worker 통합 방식

### 5.1 WASM 로딩 (Worker 내부)
```typescript
// file-sender.worker.v2.ts
import init, { 
  PacketEncoder, 
  calculate_crc32,
  ChunkPool 
} from 'pons-core-wasm';

let wasmReady = false;
let encoder: PacketEncoder;
let pool: ChunkPool;

async function initWasm() {
  await init();
  encoder = new PacketEncoder();
  pool = new ChunkPool(64 * 1024 + 22, 128);
  wasmReady = true;
}

// Worker 시작 시 WASM 초기화
initWasm().then(() => {
  self.postMessage({ type: 'ready' });
});
```

### 5.2 패킷 생성 (WASM 호출)
```typescript
// Before (TypeScript)
function createPacket(data: Uint8Array, dataSize: number): ArrayBuffer {
  const checksum = calculateCRC32(data);
  // ... 헤더 작성 로직
}

// After (WASM 호출)
function createPacket(data: Uint8Array, dataSize: number): ArrayBuffer {
  // WASM이 CRC32 계산 + 헤더 작성 + 패킷 조립을 모두 처리
  return encoder.encode(data);
}
```

### 5.3 패킷 검증 (Receiver)
```typescript
// file-receiver.worker.v2.ts
import init, { PacketDecoder } from 'pons-core-wasm';

function processChunk(packet: ArrayBuffer) {
  // WASM으로 무결성 검증
  if (!PacketDecoder.verify(new Uint8Array(packet))) {
    self.postMessage({ type: 'error', payload: 'Checksum mismatch' });
    return;
  }
  
  const header = PacketDecoder.parse_header(new Uint8Array(packet));
  // ...
}
```

---

## 6. 구현 로드맵

### Phase 1: 기반 구축 ✅ 완료
- [x] Cargo.toml 설정 (wasm-bindgen, 최적화 프로필)
- [x] CRC32 모듈 구현 (테이블 기반)
- [x] 기본 빌드 파이프라인 구축
- [x] 단위 테스트 작성 (9개 테스트 통과)

### Phase 2: 패킷 처리 ✅ 완료
- [x] PacketEncoder 구현
- [x] PacketDecoder 구현
- [x] JS ↔ WASM 데이터 전달 최적화
- [x] 통합 테스트

### Phase 3: 메모리 관리 ✅ 완료
- [x] ChunkPool 구현
- [x] 메모리 누수 테스트

### Phase 4: Worker 통합 ✅ 완료
- [x] file-sender.worker.v3.ts 생성 (WASM 버전)
- [x] file-receiver.worker.v3.ts 생성 (WASM 버전)
- [x] Vite 빌드 설정 (WASM 자동 로딩)
- [x] workerFactory.ts 업데이트 (V3 우선 사용)
- [ ] E2E 테스트

### Phase 5: 난독화 및 최적화 (진행 중)
- [x] Release 빌드 (LTO, strip 적용)
- [ ] wasm-opt 수동 적용 (버전 호환성 이슈)
- [x] 빌드 스크립트 완성
- [ ] 성능 벤치마크

---

## 7. 성능 기대치

| 항목 | TypeScript | Rust/WASM | 개선율 |
|------|------------|-----------|--------|
| CRC32 (64KB) | ~0.5ms | ~0.1ms | 5x |
| 패킷 인코딩 | ~0.3ms | ~0.05ms | 6x |
| 메모리 풀 | GC 의존 | 직접 관리 | 안정적 |

---

## 8. 보안 고려사항

### 8.1 난독화 효과
- 함수명, 변수명 제거 (WASM 바이너리)
- 제어 흐름 분석 어려움
- 역공학 비용 증가

### 8.2 한계
- WASM은 완전한 보안 솔루션이 아님
- 런타임 메모리 덤프 가능
- 알고리즘 자체는 보호되지 않음 (구현만 난독화)

---

## 9. 참고 자료

- [wasm-bindgen 가이드](https://rustwasm.github.io/wasm-bindgen/)
- [wasm-pack 문서](https://rustwasm.github.io/wasm-pack/)
- [Binaryen (wasm-opt)](https://github.com/WebAssembly/binaryen)
