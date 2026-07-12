#!/usr/bin/env python3
from __future__ import annotations

import asyncio
import base64
import hmac
import json
import os
import shutil
import ssl
import tempfile
import uuid
from pathlib import Path
from typing import Any

from aiohttp import web

VERSION = "1.2.0"

# Chunks are capped client-side at 64 MB (see PhotoDrive/Models/NetworkConfig.swift).
# Keep generous headroom above that so a client-side bump to the max chunk size
# doesn't silently start failing uploads with an opaque 413 on this server.
MAX_CHUNK_MB = 64
CLIENT_MAX_SIZE_BYTES = (MAX_CHUNK_MB + 16) * 1024 * 1024

ROOT = Path(
    os.environ.get("PHOTOSINK_ROOT", "/Volumes/PhotoArchive/iPhone Uploads")
).expanduser().resolve()
USERNAME = os.environ.get("PHOTOSINK_USERNAME", "photosink")
PASSWORD = os.environ.get("PHOTOSINK_PASSWORD", "")
HOST = os.environ.get("PHOTOSINK_HOST", "0.0.0.0")
PORT = int(os.environ.get("PHOTOSINK_PORT", "8787"))
TLS_CERT = os.environ.get("PHOTOSINK_TLS_CERT")
TLS_KEY = os.environ.get("PHOTOSINK_TLS_KEY")
BONJOUR_ENABLED = os.environ.get("PHOTOSINK_BONJOUR_ENABLED", "1").lower() not in {
    "0", "false", "no", "off"
}
BONJOUR_NAME = os.environ.get("PHOTOSINK_BONJOUR_NAME", "PhotoSink on Mac mini")
PUBLIC_HOST = os.environ.get("PHOTOSINK_PUBLIC_HOST")

STATE_ROOT = ROOT / ".photosink"
INCOMING_ROOT = STATE_ROOT / "incoming"
METADATA_ROOT = STATE_ROOT / "metadata"

UPLOAD_LOCKS: dict[str, asyncio.Lock] = {}
INIT_LOCK = asyncio.Lock()


def json_response(payload: dict[str, Any], status: int = 200) -> web.Response:
    return web.json_response(payload, status=status)


def require_auth(request: web.Request) -> None:
    header = request.headers.get("Authorization", "")
    if not header.startswith("Basic "):
        raise web.HTTPUnauthorized(
            text=json.dumps({"error": "Authentication required"}),
            content_type="application/json",
            headers={"WWW-Authenticate": 'Basic realm="PhotoSink"'},
        )

    try:
        decoded = base64.b64decode(header[6:], validate=True).decode("utf-8")
        supplied_user, supplied_password = decoded.split(":", 1)
    except Exception as exc:
        raise web.HTTPUnauthorized(
            text=json.dumps({"error": "Invalid Authorization header"}),
            content_type="application/json",
        ) from exc

    valid_user = hmac.compare_digest(supplied_user, USERNAME)
    valid_password = hmac.compare_digest(supplied_password, PASSWORD)

    if not (valid_user and valid_password):
        raise web.HTTPUnauthorized(
            text=json.dumps({"error": "Invalid username or password"}),
            content_type="application/json",
        )


def safe_relative_directory(value: str) -> Path:
    value = value.strip().lstrip("/")
    candidate = (ROOT / value).resolve()

    if candidate != ROOT and ROOT not in candidate.parents:
        raise web.HTTPBadRequest(
            text=json.dumps({"error": "Destination escapes the configured root"}),
            content_type="application/json",
        )

    return candidate


def safe_filename(value: str) -> str:
    name = Path(value).name.strip()
    if not name or name in {".", ".."}:
        raise web.HTTPBadRequest(
            text=json.dumps({"error": "Invalid filename"}),
            content_type="application/json",
        )
    return name


def metadata_path(upload_id: str) -> Path:
    return METADATA_ROOT / f"{upload_id}.json"


def part_path(upload_id: str) -> Path:
    return INCOMING_ROOT / f"{upload_id}.part"


def load_metadata(upload_id: str) -> dict[str, Any]:
    path = metadata_path(upload_id)
    if not path.exists():
        raise web.HTTPNotFound(
            text=json.dumps({"error": "Unknown upload"}),
            content_type="application/json",
        )
    return json.loads(path.read_text(encoding="utf-8"))


def save_metadata(upload_id: str, metadata: dict[str, Any]) -> None:
    target = metadata_path(upload_id)
    target.parent.mkdir(parents=True, exist_ok=True)

    fd, temp_name = tempfile.mkstemp(
        prefix=f"{upload_id}.",
        suffix=".tmp",
        dir=str(target.parent),
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(metadata, handle, separators=(",", ":"), sort_keys=True)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temp_name, target)
    finally:
        if os.path.exists(temp_name):
            os.unlink(temp_name)


def reserved_final_paths() -> set[str]:
    reserved: set[str] = set()
    if not METADATA_ROOT.exists():
        return reserved

    for path in METADATA_ROOT.glob("*.json"):
        try:
            metadata = json.loads(path.read_text(encoding="utf-8"))
            final_path = metadata.get("final_path")
            if final_path:
                reserved.add(final_path)
        except Exception:
            continue
    return reserved


def choose_final_path(destination: Path, filename: str) -> Path:
    destination.mkdir(parents=True, exist_ok=True)
    reserved = reserved_final_paths()

    candidate = destination / filename
    if not candidate.exists() and str(candidate) not in reserved:
        return candidate

    stem = candidate.stem
    suffix = candidate.suffix
    index = 1

    while True:
        candidate = destination / f"{stem} ({index}){suffix}"
        if not candidate.exists() and str(candidate) not in reserved:
            return candidate
        index += 1



def advertised_hostname() -> str:
    hostname = (PUBLIC_HOST or "").strip().rstrip(".")
    return hostname


def bonjour_txt_records() -> list[str]:
    scheme = "https" if TLS_CERT and TLS_KEY else "http"
    records = [
        f"version={VERSION}",
        f"tls={'1' if scheme == 'https' else '0'}",
        f"scheme={scheme}",
        "api=/v1",
    ]

    hostname = advertised_hostname()
    if hostname:
        records.append(f"hostname={hostname}")

    return records


async def register_bonjour(app: web.Application) -> None:
    if not BONJOUR_ENABLED:
        return

    dns_sd = Path("/usr/bin/dns-sd")
    if not dns_sd.exists():
        print("Bonjour advertisement unavailable: /usr/bin/dns-sd was not found")
        return

    try:
        process = await asyncio.create_subprocess_exec(
            str(dns_sd),
            "-R",
            BONJOUR_NAME,
            "_photosink._tcp",
            "local",
            str(PORT),
            *bonjour_txt_records(),
            stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL,
        )
        await asyncio.sleep(0.2)

        if process.returncode is not None:
            print(
                "Bonjour advertisement exited during startup with code "
                f"{process.returncode}"
            )
            return

        app["photosink_bonjour_process"] = process
        print(
            f"Bonjour: {BONJOUR_NAME}._photosink._tcp.local. on port {PORT} "
            f"({'HTTPS' if TLS_CERT and TLS_KEY else 'HTTP'})"
        )
    except Exception as exc:
        # Upload service availability must not depend on multicast DNS.
        print(f"Bonjour advertisement disabled after startup error: {exc}")


async def unregister_bonjour(app: web.Application) -> None:
    process = app.get("photosink_bonjour_process")
    if not process or process.returncode is not None:
        return

    process.terminate()
    try:
        await asyncio.wait_for(process.wait(), timeout=2)
    except asyncio.TimeoutError:
        process.kill()
        await process.wait()


async def health(request: web.Request) -> web.Response:
    require_auth(request)
    usage = shutil.disk_usage(ROOT)
    return json_response(
        {
            "status": "ok",
            "version": VERSION,
            "free_bytes": usage.free,
        }
    )


async def start_upload(request: web.Request) -> web.Response:
    require_auth(request)

    try:
        body = await request.json()
        client_file_id = str(uuid.UUID(body["client_file_id"]))
        filename = safe_filename(str(body["filename"]))
        size = int(body["size"])
        destination = safe_relative_directory(str(body.get("destination", "")))
        content_type = str(body.get("content_type", "application/octet-stream"))
    except (KeyError, ValueError, TypeError, json.JSONDecodeError) as exc:
        raise web.HTTPBadRequest(
            text=json.dumps({"error": f"Invalid upload metadata: {exc}"}),
            content_type="application/json",
        ) from exc

    if size < 0:
        raise web.HTTPBadRequest(
            text=json.dumps({"error": "File size cannot be negative"}),
            content_type="application/json",
        )

    upload_id = client_file_id
    lock = UPLOAD_LOCKS.setdefault(upload_id, asyncio.Lock())

    async with INIT_LOCK, lock:
        existing_path = metadata_path(upload_id)

        if existing_path.exists():
            metadata = load_metadata(upload_id)

            if metadata["size"] != size or metadata["filename"] != filename:
                raise web.HTTPConflict(
                    text=json.dumps(
                        {"error": "This client file ID already belongs to another file"}
                    ),
                    content_type="application/json",
                )

            completed = metadata.get("state") == "complete"
            offset = size if completed else part_path(upload_id).stat().st_size
            return json_response(
                {
                    "upload_id": upload_id,
                    "offset": offset,
                    "completed": completed,
                    "stored_name": Path(metadata["final_path"]).name,
                }
            )

        final_path = choose_final_path(destination, filename)
        incoming = part_path(upload_id)
        incoming.parent.mkdir(parents=True, exist_ok=True)

        # A previous run may have crashed after creating the .part file but
        # before metadata was persisted (no metadata file exists here, since
        # that was already checked above). Treat any such orphaned partial
        # bytes as safe to discard rather than letting touch(exist_ok=False)
        # raise and permanently wedge this upload ID.
        if incoming.exists():
            incoming.unlink()
        incoming.touch(exist_ok=False)

        metadata = {
            "upload_id": upload_id,
            "filename": filename,
            "size": size,
            "destination": str(destination),
            "final_path": str(final_path),
            "content_type": content_type,
            "state": "uploading",
        }
        save_metadata(upload_id, metadata)

        return json_response(
            {
                "upload_id": upload_id,
                "offset": 0,
                "completed": False,
                "stored_name": final_path.name,
            },
            status=201,
        )


async def upload_chunk(request: web.Request) -> web.Response:
    require_auth(request)
    upload_id = request.match_info["upload_id"]

    try:
        uuid.UUID(upload_id)
        requested_offset = int(request.headers["X-Upload-Offset"])
        expected_length = int(request.headers["X-Chunk-Length"])
    except (ValueError, KeyError) as exc:
        raise web.HTTPBadRequest(
            text=json.dumps({"error": "Missing or invalid chunk headers"}),
            content_type="application/json",
        ) from exc

    if requested_offset < 0 or expected_length < 0:
        raise web.HTTPBadRequest(
            text=json.dumps({"error": "Negative offset or chunk length"}),
            content_type="application/json",
        )

    lock = UPLOAD_LOCKS.setdefault(upload_id, asyncio.Lock())

    async with lock:
        metadata = load_metadata(upload_id)

        if metadata.get("state") == "complete":
            return json_response({"offset": metadata["size"]})

        incoming = part_path(upload_id)
        current_size = incoming.stat().st_size

        if requested_offset != current_size:
            return json_response(
                {
                    "error": "Offset mismatch",
                    "expected_offset": current_size,
                },
                status=409,
            )

        if requested_offset + expected_length > metadata["size"]:
            raise web.HTTPBadRequest(
                text=json.dumps({"error": "Chunk exceeds declared file size"}),
                content_type="application/json",
            )

        received = 0
        try:
            with incoming.open("r+b", buffering=0) as handle:
                handle.seek(requested_offset)

                async for chunk in request.content.iter_chunked(256 * 1024):
                    received += len(chunk)
                    if received > expected_length:
                        raise ValueError("Request body exceeded X-Chunk-Length")
                    handle.write(chunk)

                if received != expected_length:
                    raise ValueError(
                        f"Expected {expected_length} bytes but received {received}"
                    )

                handle.flush()
                os.fsync(handle.fileno())
        except Exception as exc:
            with incoming.open("r+b") as handle:
                handle.truncate(requested_offset)

            raise web.HTTPBadRequest(
                text=json.dumps({"error": f"Chunk rejected: {exc}"}),
                content_type="application/json",
            ) from exc

        return json_response({"offset": requested_offset + received})


async def complete_upload(request: web.Request) -> web.Response:
    require_auth(request)
    upload_id = request.match_info["upload_id"]
    lock = UPLOAD_LOCKS.setdefault(upload_id, asyncio.Lock())

    async with lock:
        metadata = load_metadata(upload_id)

        if metadata.get("state") == "complete":
            return json_response(
                {
                    "stored_name": Path(metadata["final_path"]).name,
                    "size": metadata["size"],
                }
            )

        incoming = part_path(upload_id)
        current_size = incoming.stat().st_size

        if current_size != metadata["size"]:
            return json_response(
                {
                    "error": "Upload is incomplete",
                    "expected_offset": current_size,
                },
                status=409,
            )

        final_path = Path(metadata["final_path"])
        final_path.parent.mkdir(parents=True, exist_ok=True)
        os.replace(incoming, final_path)

        metadata["state"] = "complete"
        save_metadata(upload_id, metadata)

        return json_response(
            {
                "stored_name": final_path.name,
                "size": metadata["size"],
            }
        )


@web.middleware
async def errors_as_json(
    request: web.Request,
    handler: web.RequestHandler,
) -> web.StreamResponse:
    try:
        return await handler(request)
    except web.HTTPException:
        raise
    except Exception as exc:
        return json_response({"error": f"Internal server error: {exc}"}, status=500)


def build_ssl_context() -> ssl.SSLContext | None:
    if not TLS_CERT and not TLS_KEY:
        return None
    if not TLS_CERT or not TLS_KEY:
        raise RuntimeError("Set both PHOTOSINK_TLS_CERT and PHOTOSINK_TLS_KEY")

    context = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
    context.load_cert_chain(TLS_CERT, TLS_KEY)
    return context


def create_app() -> web.Application:
    if not PASSWORD:
        raise RuntimeError("PHOTOSINK_PASSWORD must be set")

    ROOT.mkdir(parents=True, exist_ok=True)
    INCOMING_ROOT.mkdir(parents=True, exist_ok=True)
    METADATA_ROOT.mkdir(parents=True, exist_ok=True)

    app = web.Application(
        middlewares=[errors_as_json],
        client_max_size=CLIENT_MAX_SIZE_BYTES,
    )
    app.router.add_get("/v1/health", health)
    app.router.add_post("/v1/uploads", start_upload)
    app.router.add_put("/v1/uploads/{upload_id}/chunk", upload_chunk)
    app.router.add_post("/v1/uploads/{upload_id}/complete", complete_upload)
    app.on_startup.append(register_bonjour)
    app.on_cleanup.append(unregister_bonjour)
    return app


if __name__ == "__main__":
    web.run_app(
        create_app(),
        host=HOST,
        port=PORT,
        ssl_context=build_ssl_context(),
        access_log_format='%a "%r" %s %b %Tf',
    )
