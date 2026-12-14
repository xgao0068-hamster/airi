//! 只读映射文件：装包时从映射的字节上解析，不把整个包（0.3.8 约 119 MB）读进堆里。
//! 映射的是干净的文件页，不算进程 footprint，用完 munmap 就还；读进堆的话 macOS 的 malloc 会把这块大内存留着复用，
//! 装包后 footprint 一直多出一百多 MB（11-12 量过）。
//! 只在 unix 上映射（手写 mmap 声明，不加依赖）；其他平台退回整个读进来。
use crate::{Error, Result};
use std::path::Path;

pub struct Mapped {
    ptr: *const u8,
    len: usize,
    /// 退回读文件时的字节
    owned: Option<Vec<u8>>,
}

#[cfg(unix)]
mod sys {
    use std::ffi::c_void;
    pub const PROT_READ: i32 = 1;
    pub const MAP_PRIVATE: i32 = 2;
    unsafe extern "C" {
        pub fn mmap(addr: *mut c_void, len: usize, prot: i32, flags: i32, fd: i32, off: i64) -> *mut c_void;
        pub fn munmap(addr: *mut c_void, len: usize) -> i32;
    }
}

impl Mapped {
    pub fn open(path: &Path) -> Result<Mapped> {
        let fail = |e: std::io::Error| Error::new(format!("读包失败 {}：{e}", path.display()));
        #[cfg_attr(not(unix), allow(unused_variables))]
        let file = std::fs::File::open(path).map_err(fail)?;
        #[cfg(unix)]
        if let len @ 1.. = file.metadata().map_err(fail)?.len() as usize {
            use std::os::fd::AsRawFd;
            // SAFETY：只读私有映射；file 在映射期间不必保持打开。读的时候文件被原地截短会出 SIGBUS——
            // 美术换包是整体替换文件（新 inode），不会原地截短。
            let p = unsafe { sys::mmap(std::ptr::null_mut(), len, sys::PROT_READ, sys::MAP_PRIVATE, file.as_raw_fd(), 0) };
            if p as isize != -1 {
                return Ok(Mapped { ptr: p as *const u8, len, owned: None });
            }
        }
        let v = std::fs::read(path).map_err(fail)?;
        Ok(Mapped { ptr: v.as_ptr(), len: v.len(), owned: Some(v) })
    }
    pub fn bytes(&self) -> &[u8] {
        match &self.owned {
            Some(v) => v,
            // SAFETY：映射在 self 活着时一直有效
            None => unsafe { std::slice::from_raw_parts(self.ptr, self.len) },
        }
    }
}

impl Drop for Mapped {
    fn drop(&mut self) {
        #[cfg(unix)]
        if self.owned.is_none() {
            // SAFETY：ptr/len 是 mmap 返回的
            unsafe { sys::munmap(self.ptr as *mut _, self.len) };
        }
    }
}
