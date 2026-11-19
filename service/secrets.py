"""Encrypted API-key storage for the local single-user service.

On Windows the keys are protected with the current user's DPAPI profile and
written to ``<data-dir>/secrets.bin``. The file never contains plaintext:
unavailable platforms and unreadable blobs raise explicit errors instead of
falling back to a plain file.

Schema v12 keys each endpoint separately, so the file holds a
``{provider_id: key}`` map. A v11 file holds one bare key; it is read as the
``default`` entry and rewritten in the map form on the next save, so an
upgraded install keeps working without the user re-entering anything.
"""

import ctypes
import json
import os
from pathlib import Path
import sys
import tempfile

MAGIC = b'PET3D-SECRETS-1\n'
MAX_KEY_BYTES = 16384
MAX_PROVIDER_ID_CHARS = 64
CRYPTPROTECT_UI_FORBIDDEN = 0x1
# The key the single-endpoint v11 file migrates into, matching
# service/settings.py DEFAULT_PROVIDER_ID.
LEGACY_PROVIDER_ID = 'default'


class SecretsError(Exception):
    """Explicit credential-storage failure with a protocol-friendly code."""

    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


class _DataBlob(ctypes.Structure):
    _fields_ = [('cbData', ctypes.c_uint32), ('pbData', ctypes.c_void_p)]


def _win32_api():
    if sys.platform != 'win32':
        raise SecretsError('secrets_unsupported',
                           'Secure key storage is only available on Windows.')
    cached = getattr(_win32_api, '_cached', None)
    if cached is not None:
        return cached
    crypt32 = ctypes.WinDLL('crypt32', use_last_error=True)
    kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
    crypt32.CryptProtectData.restype = ctypes.c_int
    crypt32.CryptProtectData.argtypes = [
        ctypes.POINTER(_DataBlob), ctypes.c_void_p, ctypes.POINTER(_DataBlob),
        ctypes.c_void_p, ctypes.c_void_p, ctypes.c_uint32,
        ctypes.POINTER(_DataBlob),
    ]
    crypt32.CryptUnprotectData.restype = ctypes.c_int
    crypt32.CryptUnprotectData.argtypes = [
        ctypes.POINTER(_DataBlob), ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(_DataBlob), ctypes.c_void_p, ctypes.c_void_p,
        ctypes.c_uint32, ctypes.POINTER(_DataBlob),
    ]
    kernel32.LocalFree.restype = ctypes.c_void_p
    kernel32.LocalFree.argtypes = [ctypes.c_void_p]
    _win32_api._cached = (crypt32, kernel32)
    return _win32_api._cached


def _protect(data):
    crypt32, kernel32 = _win32_api()
    buffer = ctypes.create_string_buffer(data, len(data))
    blob_in = _DataBlob(len(data), ctypes.cast(buffer, ctypes.c_void_p))
    blob_out = _DataBlob()
    ok = crypt32.CryptProtectData(
        ctypes.byref(blob_in), None, None, None, None,
        CRYPTPROTECT_UI_FORBIDDEN, ctypes.byref(blob_out))
    if not ok:
        raise SecretsError('secrets_unavailable',
                           'Windows DPAPI could not encrypt the key.')
    try:
        return ctypes.string_at(blob_out.pbData, blob_out.cbData)
    finally:
        kernel32.LocalFree(blob_out.pbData)


def _unprotect(data):
    crypt32, kernel32 = _win32_api()
    buffer = ctypes.create_string_buffer(data, len(data))
    blob_in = _DataBlob(len(data), ctypes.cast(buffer, ctypes.c_void_p))
    blob_out = _DataBlob()
    description = ctypes.c_void_p()
    ok = crypt32.CryptUnprotectData(
        ctypes.byref(blob_in), ctypes.byref(description), None, None, None,
        CRYPTPROTECT_UI_FORBIDDEN, ctypes.byref(blob_out))
    try:
        if not ok:
            raise SecretsError('secrets_unreadable',
                               'Stored key could not be decrypted for this user.')
        return ctypes.string_at(blob_out.pbData, blob_out.cbData)
    finally:
        if blob_out.pbData:
            kernel32.LocalFree(blob_out.pbData)
        if description.value:
            kernel32.LocalFree(description)


def _atomic_write(path, content):
    descriptor, name = tempfile.mkstemp(prefix='.secrets-', suffix='.tmp',
                                        dir=path.parent)
    temporary = Path(name)
    try:
        with os.fdopen(descriptor, 'wb') as stream:
            stream.write(content)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, path)
    finally:
        try:
            temporary.unlink(missing_ok=True)
        except OSError:
            pass


class SecretStore:
    """Encrypted key file owned by one data directory.

    The file stores one key per endpoint. The public surface keeps the
    single-key helpers (`save`/`load`/`clear` without an id) so existing callers
    and tests keep working; those target the ``default`` endpoint.
    """

    def __init__(self, directory):
        self.path = Path(directory) / 'secrets.bin'

    @property
    def available(self):
        return sys.platform == 'win32'

    def save(self, key, provider_id=LEGACY_PROVIDER_ID):
        """Store one endpoint's key, preserving the other endpoints' keys."""
        if type(key) is not str or not key:
            raise SecretsError('invalid_key', 'An API key string is required.')
        provider_id = _provider_id(provider_id)
        data = key.encode('utf-8')
        if len(data) > MAX_KEY_BYTES:
            raise SecretsError('invalid_key', 'The API key is too long.')
        # A first save has no file yet, so a missing store reads as "no keys".
        keys = self._read_map(missing_ok=True)
        keys[provider_id] = key
        blob = _protect(json.dumps(keys, sort_keys=True).encode('utf-8'))
        try:
            self.path.parent.mkdir(parents=True, exist_ok=True)
            _atomic_write(self.path, MAGIC + blob)
        except OSError as exc:
            raise SecretsError('secrets_unavailable',
                               'The key could not be saved securely.') from exc

    def load(self, provider_id=LEGACY_PROVIDER_ID):
        keys = self._read_map()
        if provider_id not in keys:
            raise SecretsError('secrets_missing',
                               'No API key is configured for this endpoint.')
        return keys[provider_id]

    def clear(self, provider_id=None):
        """Remove one endpoint's key, or the whole file when no id is given."""
        if provider_id is None:
            try:
                self.path.unlink()
            except FileNotFoundError:
                return False
            except OSError as exc:
                raise SecretsError('secrets_unreadable',
                                   'The stored key could not be removed.') from exc
            return True
        provider_id = _provider_id(provider_id)
        keys = self._read_map(missing_ok=True)
        if provider_id not in keys:
            return False
        del keys[provider_id]
        try:
            if keys:
                self.path.parent.mkdir(parents=True, exist_ok=True)
                blob = _protect(json.dumps(keys, sort_keys=True).encode('utf-8'))
                _atomic_write(self.path, MAGIC + blob)
            else:
                self.path.unlink()
        except FileNotFoundError:
            return True
        except OSError as exc:
            raise SecretsError('secrets_unavailable',
                               'The key could not be removed securely.') from exc
        return True

    def stored_ids(self):
        """Endpoint ids that currently hold a key; never returns the keys."""
        return sorted(self._read_map(missing_ok=True))

    def _read_map(self, missing_ok=False):
        """Return ``{provider_id: key}``; a v11 single-key file becomes one entry."""
        try:
            raw = self.path.read_bytes()
        except FileNotFoundError:
            if missing_ok:
                return {}
            raise SecretsError('secrets_missing',
                               'No API key is configured.') from None
        except OSError as exc:
            raise SecretsError('secrets_unreadable',
                               'The stored key could not be read.') from exc
        if not raw.startswith(MAGIC):
            raise SecretsError('secrets_unreadable',
                               'The stored key file is not recognized.')
        blob = raw[len(MAGIC):]
        if not blob:
            raise SecretsError('secrets_unreadable',
                               'The stored key file is empty.')
        if sys.platform != 'win32':
            raise SecretsError('secrets_unsupported',
                               'Secure key storage is only available on Windows.')
        try:
            text = _unprotect(blob).decode('utf-8')
        except UnicodeDecodeError as exc:
            raise SecretsError('secrets_unreadable',
                               'The stored key is not valid text.') from exc
        if not text:
            raise SecretsError('secrets_unreadable',
                               'The stored key is empty.')
        # A v11 file holds the bare key, which is never valid JSON in practice
        # (keys are opaque tokens). A JSON object is always the map form.
        if text.startswith('{'):
            try:
                value = json.loads(text)
            except ValueError as exc:
                raise SecretsError('secrets_unreadable',
                                   'The stored key file is not valid JSON.') from exc
            if not isinstance(value, dict):
                raise SecretsError('secrets_unreadable',
                                   'The stored key map is not an object.')
            result = {}
            for key_id, key in value.items():
                if type(key) is str and key:
                    result[str(key_id)] = key
            return result
        return {LEGACY_PROVIDER_ID: text}


def _provider_id(value):
    if type(value) is not str or not value or len(value) > MAX_PROVIDER_ID_CHARS:
        raise SecretsError('invalid_key',
                           'The endpoint id must be a short non-empty string.')
    return value


def secret_store_for(store):
    """Return the store's injected secret backend or the default data-dir file."""
    existing = getattr(store, 'secrets_store', None)
    if existing is not None:
        return existing
    path = getattr(store, 'path', None)
    directory = Path(path).parent if path is not None else Path('.')
    return SecretStore(directory)


def active_provider_id(store):
    """The endpoint id the settings document currently points at."""
    settings = getattr(store, 'settings', None)
    if isinstance(settings, dict):
        ai = settings.get('ai')
        if isinstance(ai, dict):
            value = ai.get('active')
            if type(value) is str and value:
                return value
    return LEGACY_PROVIDER_ID


def load_key_for(store, provider_id=None):
    """Load one endpoint's key without ever persisting or echoing it."""
    supplier = getattr(store, 'ai_key_provider', None)
    if supplier is not None:
        value = supplier()
        if type(value) is not str or not value.strip():
            raise SecretsError('secrets_missing', 'No API key is configured.')
        return value
    backend = secret_store_for(store)
    # A v11 backend implements `load()` with no arguments. Fall back to it when
    # the endpoint-aware signature is not available, so an injected fake (tests,
    # tooling) keeps working without knowing about endpoint ids.
    try:
        return backend.load(active_provider_id(store) if provider_id is None else provider_id)
    except TypeError:
        return backend.load()
