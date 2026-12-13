"""Unlock only the configured release keychain without putting its password in argv."""
import ctypes


def unlock(path, password):
    security = ctypes.CDLL('/System/Library/Frameworks/Security.framework/Security')
    core = ctypes.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
    security.SecKeychainOpen.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_void_p)]
    security.SecKeychainOpen.restype = ctypes.c_int32
    security.SecKeychainUnlock.argtypes = [ctypes.c_void_p, ctypes.c_uint32, ctypes.c_char_p, ctypes.c_bool]
    security.SecKeychainUnlock.restype = ctypes.c_int32
    core.CFRelease.argtypes = [ctypes.c_void_p]
    core.CFRelease.restype = None
    ref = ctypes.c_void_p()
    code = security.SecKeychainOpen(str(path).encode(), ctypes.byref(ref))
    if code:
        raise RuntimeError(f'Cannot open release keychain (OSStatus {code})')
    try:
        value = password.encode()
        code = security.SecKeychainUnlock(ref, len(value), value, True)
        if code:
            raise RuntimeError(f'Cannot unlock release keychain (OSStatus {code})')
    finally:
        core.CFRelease(ref)
