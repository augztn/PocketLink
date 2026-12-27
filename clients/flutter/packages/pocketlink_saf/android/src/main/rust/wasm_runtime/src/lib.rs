use jni::objects::{JByteArray, JObject};
use jni::sys::{jint, jsize};
use jni::JNIEnv;
use std::error::Error;
use std::panic::{catch_unwind, AssertUnwindSafe};
use wasmer::{imports, Instance, Module, Store, TypedFunction};

const MAX_SMOKE_MODULE_BYTES: usize = 4 * 1024 * 1024;

fn invalid_module_length() -> std::io::Error {
    std::io::Error::new(
        std::io::ErrorKind::InvalidInput,
        "WASM smoke module size is outside the permitted range",
    )
}

fn validate_module_length(length: usize) -> Result<usize, std::io::Error> {
    if length == 0 || length > MAX_SMOKE_MODULE_BYTES {
        return Err(invalid_module_length());
    }
    Ok(length)
}

fn validate_jni_module_length(length: jsize) -> Result<usize, std::io::Error> {
    let length = usize::try_from(length).map_err(|_| invalid_module_length())?;
    validate_module_length(length)
}

fn execute_add_one(module_bytes: &[u8], value: i32) -> Result<i32, Box<dyn Error>> {
    validate_module_length(module_bytes.len())?;

    let mut store = Store::default();
    let module = Module::new(&store, module_bytes)?;
    let instance = Instance::new(&mut store, &module, &imports! {})?;
    let add_one: TypedFunction<i32, i32> =
        instance.exports.get_function("add_one")?.typed(&store)?;
    Ok(add_one.call(&mut store, value)?)
}

/// JNI smoke-test entry point. This intentionally exposes only one fixed,
/// import-free function contract; it is not a general workload execution API.
#[no_mangle]
pub extern "system" fn Java_io_github_augztn_pocketlink_ssdbridge_WasmRuntimeNative_nativeRunAddOne(
    mut env: JNIEnv,
    _receiver: JObject,
    module: JByteArray,
    value: jint,
) -> jint {
    let result = catch_unwind(AssertUnwindSafe(|| -> Result<i32, String> {
        let length = env
            .get_array_length(&module)
            .map_err(|error| format!("Could not inspect WASM module length: {error}"))?;
        validate_jni_module_length(length).map_err(|error| error.to_string())?;
        let bytes = env
            .convert_byte_array(&module)
            .map_err(|error| format!("Could not read WASM module bytes: {error}"))?;
        execute_add_one(&bytes, value)
            .map_err(|error| format!("WASM smoke execution failed: {error}"))
    }));

    match result {
        Ok(Ok(value)) => value,
        Ok(Err(message)) => {
            let _ = env.throw_new("java/lang/IllegalArgumentException", message);
            -1
        }
        Err(_) => {
            let _ = env.throw_new(
                "java/lang/IllegalStateException",
                "The embedded WebAssembly engine trapped unexpectedly",
            );
            -1
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{
        execute_add_one, validate_jni_module_length, validate_module_length,
        MAX_SMOKE_MODULE_BYTES,
    };
    use jni::sys::jsize;

    const ADD_ONE_WAT: &[u8] = br#"
        (module
          (func (export "add_one") (param i32) (result i32)
            local.get 0
            i32.const 1
            i32.add))
    "#;

    #[test]
    fn validates_native_module_lengths_without_narrowing() {
        assert!(validate_module_length(0).is_err());
        assert_eq!(validate_module_length(1).unwrap(), 1);
        assert_eq!(
            validate_module_length(MAX_SMOKE_MODULE_BYTES).unwrap(),
            MAX_SMOKE_MODULE_BYTES
        );
        assert!(validate_module_length(MAX_SMOKE_MODULE_BYTES + 1).is_err());
    }

    #[test]
    fn validates_jni_array_lengths_before_copying() {
        assert!(validate_jni_module_length(0).is_err());
        assert!(validate_jni_module_length(-1).is_err());
        assert_eq!(validate_jni_module_length(1).unwrap(), 1);
        assert_eq!(
            validate_jni_module_length(MAX_SMOKE_MODULE_BYTES as jsize).unwrap(),
            MAX_SMOKE_MODULE_BYTES
        );
        assert!(validate_jni_module_length((MAX_SMOKE_MODULE_BYTES + 1) as jsize).is_err());
    }

    #[test]
    fn executes_a_bounded_import_free_smoke_module() {
        assert_eq!(execute_add_one(ADD_ONE_WAT, 41).unwrap(), 42);
    }

    #[test]
    fn rejects_empty_and_oversized_modules_before_compilation() {
        assert!(execute_add_one(&[], 1).is_err());
        let oversized = vec![0; MAX_SMOKE_MODULE_BYTES + 1];
        assert!(execute_add_one(&oversized, 1).is_err());
    }
}
