//! Optional streaming SHA-256 via Windows CNG. The GDScript loader owns file IO,
//! cancellation, cache admission and the portable HashingContext fallback.
use godot::prelude::*;
use std::{ffi::c_void, ptr::null_mut};

type Handle = *mut c_void;

#[link(name = "bcrypt")]
unsafe extern "system" {
    fn BCryptOpenAlgorithmProvider(
        algorithm: *mut Handle,
        name: *const u16,
        implementation: *const u16,
        flags: u32,
    ) -> i32;
    fn BCryptCreateHash(
        algorithm: Handle,
        hash: *mut Handle,
        object: Handle,
        object_len: u32,
        secret: Handle,
        secret_len: u32,
        flags: u32,
    ) -> i32;
    fn BCryptHashData(hash: Handle, data: *const u8, len: u32, flags: u32) -> i32;
    fn BCryptFinishHash(hash: Handle, data: *mut u8, len: u32, flags: u32) -> i32;
    fn BCryptDestroyHash(hash: Handle) -> i32;
    fn BCryptCloseAlgorithmProvider(algorithm: Handle, flags: u32) -> i32;
}

#[derive(GodotClass)]
#[class(base=RefCounted)]
struct GSWindowsDigest {
    _base: Base<RefCounted>,
    algorithm: Handle,
    hash: Handle,
    ready: bool,
}

#[godot_api]
impl IRefCounted for GSWindowsDigest {
    fn init(base: Base<RefCounted>) -> Self {
        let mut state = Self {
            _base: base,
            algorithm: null_mut(),
            hash: null_mut(),
            ready: false,
        };
        let name: Vec<_> = "SHA256\0".encode_utf16().collect();
        // CNG allocates and frees the hash storage with the hash handle.
        unsafe {
            if BCryptOpenAlgorithmProvider(&mut state.algorithm, name.as_ptr(), null_mut(), 0) >= 0
            {
                state.ready = BCryptCreateHash(
                    state.algorithm,
                    &mut state.hash,
                    null_mut(),
                    0,
                    null_mut(),
                    0,
                    0,
                ) >= 0;
            }
        }
        state
    }
}

#[godot_api]
impl GSWindowsDigest {
    #[func]
    fn is_ready(&self) -> bool {
        self.ready
    }

    #[func]
    fn append_bytes(&mut self, data: PackedByteArray) -> bool {
        let bytes = data.as_slice();
        self.ready = self.ready
            && bytes.len() <= u32::MAX as usize
            && unsafe { BCryptHashData(self.hash, bytes.as_ptr(), bytes.len() as u32, 0) >= 0 };
        self.ready
    }

    #[func]
    fn finish_bytes(&mut self) -> PackedByteArray {
        let mut out = [0u8; 32];
        let ok = self.ready && unsafe { BCryptFinishHash(self.hash, out.as_mut_ptr(), 32, 0) >= 0 };
        self.ready = false;
        if ok {
            PackedByteArray::from(&out[..])
        } else {
            PackedByteArray::new()
        }
    }
}

impl Drop for GSWindowsDigest {
    fn drop(&mut self) {
        unsafe {
            if !self.hash.is_null() {
                BCryptDestroyHash(self.hash);
            }
            if !self.algorithm.is_null() {
                BCryptCloseAlgorithmProvider(self.algorithm, 0);
            }
        }
    }
}
