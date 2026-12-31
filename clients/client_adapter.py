#!/usr/bin/env python3
"""Agent Suite headless capability gate. Does not launch models or read provider data."""
import argparse
import json
import re
import shutil
import sys
import uuid

ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,119}\Z")
OPEN_SESSION = re.compile(r"ses_[A-Za-z0-9]{1,120}\Z")
MODEL = re.compile(r"[A-Za-z0-9][A-Za-z0-9._:/-]{0,159}\Z")
MAX_MESSAGE = 16000
MAX_INPUT = 65536
PROVIDERS = {"codex", "opencode"}
BOUND = {"provider", "projectID", "agentID", "sessionID", "requestID", "coordinatorID", "model"}

def is_uuid(value):
    if not isinstance(value, str):
        return False
    try:
        return str(uuid.UUID(value)) == value.lower()
    except ValueError:
        return False

def status(provider):
    if provider not in PROVIDERS:
        raise ValueError("Proveedor no admitido")
    installed = shutil.which(provider) is not None
    if provider == "codex":
        reason = "La reanudación no ofrece una política verificada que desactive toda ejecución, incluidos shell y MCP."
    else:
        reason = "No se ha verificado un CLI disponible ni una política efectiva que bloquee todas las herramientas."
    return {
        "provider": provider,
        "cliAvailable": installed,
        "headlessSupported": False,
        "connected": False,
        "state": "unsupported",
        "detail": reason,
        "route": "coordinator",
    }

def validate(request):
    if not isinstance(request, dict) or set(request) != BOUND | {"body", "authorization", "delivery"}:
        raise ValueError("Formato de petición inválido")
    provider = request["provider"]
    if not isinstance(provider, str) or provider not in PROVIDERS:
        raise ValueError("Proveedor no admitido")
    for key in ("projectID", "agentID", "coordinatorID"):
        value = request[key]
        if not isinstance(value, str) or not ID.fullmatch(value):
            raise ValueError("Identificador inválido: " + key)
    if not is_uuid(request["requestID"]):
        raise ValueError("La petición exige un UUID explícito")
    session = request["sessionID"]
    if provider == "codex":
        valid_session = is_uuid(session)
    else:
        valid_session = isinstance(session, str) and bool(OPEN_SESSION.fullmatch(session))
    if not valid_session:
        raise ValueError("Sesión explícita inválida")
    if not isinstance(request["model"], str) or not MODEL.fullmatch(request["model"]):
        raise ValueError("Modelo explícito inválido")
    body = request["body"]
    if not isinstance(body, str) or not body.strip() or len(body.encode("utf-8")) > MAX_MESSAGE:
        raise ValueError("Mensaje vacío o demasiado largo")
    binding = {key: request[key] for key in BOUND}
    authorization = request["authorization"]
    if not isinstance(authorization, dict) or authorization != {
        **binding, "singleRequest": True, "purpose": "status", "allowNetwork": False,
        "allowCommands": False, "allowWrites": False,
    } or any(authorization[key] is not expected for key, expected in {
        "singleRequest": True, "allowNetwork": False, "allowCommands": False, "allowWrites": False,
    }.items()):
        raise ValueError("La autorización no coincide con esta petición única")
    delivery = request["delivery"]
    if not isinstance(delivery, dict) or delivery != {
        "id": request["requestID"], "projectID": request["projectID"],
        "agentID": request["agentID"], "coordinatorID": request["coordinatorID"],
    }:
        raise ValueError("Falta el reenvío explícito del coordinador")
    # Esta validación no prueba quién escribió el JSON. No sirve de autorización real.
    return binding

def dispatch(request):
    binding = validate(request)
    capability = status(binding["provider"])
    # Fail closed. Never execute, connect, use credentials or send the user's text.
    return {**binding, **capability, "launched": False, "reply": None}

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    subs = parser.add_subparsers(dest="action", required=True)
    s = subs.add_parser("status")
    s.add_argument("provider", choices=sorted(PROVIDERS))
    subs.add_parser("dispatch")
    args = parser.parse_args(argv)
    try:
        if args.action == "status":
            result = status(args.provider)
        else:
            raw = sys.stdin.buffer.read(MAX_INPUT + 1)
            if len(raw) > MAX_INPUT:
                raise ValueError("Petición demasiado grande")
            def unique_pairs(pairs):
                out = {}
                for key, value in pairs:
                    if key in out:
                        raise ValueError("Clave duplicada")
                    out[key] = value
                return out
            result = dispatch(json.loads(raw, object_pairs_hook=unique_pairs))
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except (ValueError, TypeError, UnicodeError):
        print(json.dumps({"state": "rejected", "launched": False, "detail": "Solicitud inválida"}, ensure_ascii=False))
        return 2

if __name__ == "__main__":
    sys.exit(main())
