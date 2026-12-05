//! polysmelt's mesh readers behind a C ABI, for libraster's model.c: a model's bytes into flat
//! positions and triangles, which libraster then holds to its own caps. Nothing unwinds into C.

use std::ffi::{CStr, c_char};
use std::panic::{AssertUnwindSafe, catch_unwind};

use polysmelt::document::Pose;
use polysmelt::{Keep, Loader};


/// A caller that breaks the contract: says what, and aborts.
fn require(holds: bool, what: &str) {
    if !holds {
        eprintln!("raster-models: {what}");
        std::process::abort();
    }
}

const TRIANGLES_MAXIMUM: usize = 4_000_000; // libraster's MODEL_TRIANGLES_MAXIMUM
const VERTICES_MAXIMUM: usize = 12_000_000; // libraster's MODEL_VERTICES_MAXIMUM

/// x, y, z of each vertex, then three vertex indexes a triangle; owned by Rust until
/// raster_models_free.
#[repr(C)]
pub struct RasterModelsMesh {
    pub positions: *mut f32,
    pub vertex_count: usize,
    pub corners: *mut u32,
    pub triangle_count: usize,
}

fn mesh_read(bytes: &[u8], name: &str) -> Option<(Vec<f32>, Vec<u32>)> {
    let keep = Keep::LIGHT
        .with_materials(false)
        .with_textures(false)
        .with_lines_and_points(false)
        .with_max_triangles(TRIANGLES_MAXIMUM);
    let document = Loader::new().keep(keep).read(bytes.to_vec(), name).ok()?;
    let flat = document.flatten(Pose::Rest).ok()??;
    let (mut positions, mut corners) = (Vec::new(), Vec::new());
    for prim in &flat.prims {
        let first = u32::try_from(positions.len() / 3).ok()?;
        let vertex_count = positions.len() / 3 + prim.positions.len();
        if vertex_count > VERTICES_MAXIMUM || corners.len() / 3 + prim.indices.len() / 3 > TRIANGLES_MAXIMUM {
            return None;
        }
        positions.extend(prim.positions.iter().flatten());
        for &corner in &prim.indices[..prim.indices.len() / 3 * 3] {
            corners.push(first.checked_add(corner)?);
        }
    }
    Some((positions, corners))
}

// (hole models-panic-ends-pearuser :tags (raster pre-release) :sev gap) a panic in polysmelt is caught here in figer and currant, but ends pearuser, whose rust-util-deps builds with panic = "abort".
/// Reads length bytes as the model name names, by its extension; false when polysmelt refuses
/// it or it is past the caps. A true read is released with raster_models_free.
///
/// # Safety
/// bytes holds length bytes, name is a C string and mesh is writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn raster_models_read(
    bytes: *const u8,
    length: usize,
    name: *const c_char,
    mesh: *mut RasterModelsMesh,
) -> bool {
    require(!bytes.is_null() && !name.is_null() && !mesh.is_null(), "raster_models_read: a null pointer");
    let bytes = unsafe { std::slice::from_raw_parts(bytes, length) };
    let Ok(name) = unsafe { CStr::from_ptr(name) }.to_str() else { return false };
    let Ok(Some((positions, corners))) = catch_unwind(AssertUnwindSafe(|| mesh_read(bytes, name))) else { return false };
    let (positions, corners) = (positions.into_boxed_slice(), corners.into_boxed_slice());
    let read = RasterModelsMesh {
        vertex_count: positions.len() / 3,
        triangle_count: corners.len() / 3,
        positions: Box::into_raw(positions).cast(),
        corners: Box::into_raw(corners).cast(),
    };
    unsafe { mesh.write(read) };
    true
}

/// # Safety
/// mesh is one raster_models_read filled, released once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn raster_models_free(mesh: *mut RasterModelsMesh) {
    require(!mesh.is_null(), "raster_models_free: a null pointer");
    let mesh = unsafe { &mut *mesh };
    unsafe {
        drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(mesh.positions, mesh.vertex_count * 3)));
        drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(mesh.corners, mesh.triangle_count * 3)));
    }
    *mesh = RasterModelsMesh { positions: std::ptr::null_mut(), vertex_count: 0, corners: std::ptr::null_mut(), triangle_count: 0 };
}
