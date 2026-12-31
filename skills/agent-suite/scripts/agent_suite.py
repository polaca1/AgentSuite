#!/usr/bin/env python3
"""Local cooperative Agent Suite bridge, Python 3.9+ (standard library only)."""
import argparse
import datetime as dt
import json
import math
import os
from pathlib import Path
import re
import stat
import tempfile
import uuid

ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}\Z")
STATUS = ("working", "waiting", "done", "offline", "error")
ROLE = ("worker", "coordinator")
KIND = ("agent", "bot", "model")
MAX_JSON = 65536
MAX_TEXT = 8000

def safe_id(s):
    if not isinstance(s, str) or not ID.fullmatch(s):
        raise ValueError("Invalid identifier")
    return s

def uuid_id(s):
    if not isinstance(s, str) or str(uuid.UUID(s)) != s:
        raise ValueError("Expected lowercase canonical UUID")
    return s

def now():
    return dt.datetime.now(dt.timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")

def timestamp(s):
    if not isinstance(s, str) or not s.endswith("Z"):
        raise ValueError("Expected UTC ISO 8601 timestamp")
    parsed = dt.datetime.fromisoformat(s[:-1] + "+00:00")
    if parsed.tzinfo is None or "T" not in s:
        raise ValueError("Invalid timestamp")
    return parsed

def txt(s, limit=MAX_TEXT):
    if not isinstance(s, str) or not s.strip() or len(s) > limit or "\x00" in s:
        raise ValueError("Invalid or oversized text")
    return s

def checked_dir(path, create=False):
    if create:
        try:
            path.mkdir(mode=0o700)
        except FileExistsError:
            pass
    if not stat.S_ISDIR(path.lstat().st_mode):
        raise ValueError(f"Not a real directory: {path.name}")
    return path

def regular(path):
    if not stat.S_ISREG(path.lstat().st_mode):
        raise ValueError(f"Not a regular file: {path.name}")

def read(path):
    regular(path)
    # O_NOFOLLOW closes the direct symlink-open race on macOS and Linux.
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    with os.fdopen(fd, "rb") as f:
        if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
            raise ValueError("Not a regular file")
        data = f.read(MAX_JSON + 1)
    if len(data) > MAX_JSON:
        raise ValueError("Oversized JSON")
    def unique_pairs(pairs):
        d = {}
        for key, value in pairs:
            if key in d:
                raise ValueError("Duplicate JSON field")
            d[key] = value
        return d
    obj = json.loads(data, object_pairs_hook=unique_pairs)
    if not isinstance(obj, dict):
        raise ValueError("Expected JSON object")
    return obj

def write(path, obj, replace=False):
    checked_dir(path.parent)
    data = (json.dumps(obj, ensure_ascii=False, allow_nan=False, sort_keys=True) + "\n").encode()
    if len(data) > MAX_JSON:
        raise ValueError("Oversized JSON")
    fd, filename = tempfile.mkstemp(prefix=".agent-suite-", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(fd,"wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if replace:
            regular(path)
            os.replace(filename, path)
        else:
            # Immutable creation without replacing an existing file.
            os.link(filename, path)
    finally:
        try:
            os.unlink(filename)
        except FileNotFoundError:
            pass

def project_path(root, pid, create=False):
    root = Path(root).expanduser().absolute()
    checked_dir(root, create)
    base = checked_dir(root / "projects", create)
    return checked_dir(base / safe_id(pid), create)

def project_record(p, pid):
    obj = read(p / "project.json")
    if set(obj) != {"id","name","coordinatorID","updatedAt"} or obj["id"] != pid:
        raise ValueError("Project record mismatch")
    txt(obj["name"], 256); timestamp(obj["updatedAt"])
    if obj["coordinatorID"] is not None:
        safe_id(obj["coordinatorID"])
    return obj

def fraction(s):
    v = float(s)
    if not math.isfinite(v) or not 0 <= v <= 1:
        raise ValueError("Progress must be 0..1")
    return v

def agent_record(path, pid, aid):
    obj = read(path)
    fields = {"id","projectID","displayName","model","role","status","task","detail","progress","updatedAt"}
    if not fields <= set(obj) or set(obj) - fields - {"provider","parentAgentID","kind","specialty","autoRoute","profileID"} or obj["id"] != aid or obj["projectID"] != pid:
        raise ValueError("Agent record mismatch")
    for field in ("displayName","model","task","detail"):
        txt(obj[field], 256 if field in ("displayName","model") else MAX_TEXT)
    if "provider" in obj: txt(obj["provider"], 256)
    if obj.get("parentAgentID") is not None:
        if safe_id(obj["parentAgentID"])==aid: raise ValueError("An agent cannot be its own parent")
    if obj.get("kind") is not None and obj["kind"] not in KIND:
        raise ValueError("Invalid agent kind")
    if obj.get("specialty") is not None: txt(obj["specialty"],256)
    if obj.get("profileID") is not None: safe_id(obj["profileID"])
    if "autoRoute" in obj and (type(obj["autoRoute"]) is not bool or obj["role"]!="coordinator"):
        raise ValueError("Invalid coordinator autoRoute flag")
    if obj["role"] not in ROLE or obj["status"] not in STATUS:
        raise ValueError("Invalid role/status")
    if obj["progress"] is not None:
        if type(obj["progress"]) not in (int,float):
            raise ValueError("Invalid progress")
        fraction(obj["progress"])
    timestamp(obj["updatedAt"])
    return obj

def profile_record(p,pid,profile_id):
    profile_id=safe_id(profile_id)
    obj=read(checked_dir(p/"profiles")/(profile_id+".json"))
    fields={"id","projectID","displayName","specialty","kind","role","reviewVersion","score","summary","source","reviewedAt","status","model"}
    if set(obj)!=fields or obj["id"]!=profile_id or obj["projectID"]!=pid:
        raise ValueError("Historical profile mismatch")
    if obj["status"]!="historical" or obj["kind"] not in KIND or obj["role"] not in ROLE:
        raise ValueError("Invalid historical profile")
    for key in ("displayName","specialty","reviewVersion","source","reviewedAt","summary"):
        txt(obj[key],MAX_TEXT if key=="summary" else 256)
    dt.date.fromisoformat(obj["reviewedAt"])
    if obj["model"] is not None: txt(obj["model"],256)
    if obj["score"] is not None and (type(obj["score"]) is not int or not 0<=obj["score"]<=100):
        raise ValueError("Invalid historical score")
    return obj

def profile_messages_dir(p,profile_id,create=False):
    return checked_dir(checked_dir(p/"profile-messages",create)/safe_id(profile_id),create)

def profile_transfer_dir(p,profile_id,create=False):
    return checked_dir(checked_dir(p/"profile-transfers",create)/safe_id(profile_id),create)

def profile_message(path,pid,profile_id):
    obj=read(path)
    fields={"id","projectID","profileID","author","body","createdAt"}
    if not fields<=set(obj) or set(obj)-fields-{"coordinatorID"} or obj["profileID"]!=profile_id or obj["projectID"]!=pid:
        raise ValueError("Profile message recipient mismatch")
    if uuid_id(obj["id"])!=path.stem or obj["author"]!="user": raise ValueError("Invalid profile message")
    if obj.get("coordinatorID") is not None: safe_id(obj["coordinatorID"])
    timestamp(obj["createdAt"]); txt(obj["body"])
    return obj

def profile_transfer(p,profile_message_obj):
    m=profile_message_obj
    try:
        obj=read(profile_transfer_dir(p,m["profileID"])/(m["id"]+".json"))
    except FileNotFoundError:
        return None
    expected={"id":m["id"],"projectID":m["projectID"],"profileID":m["profileID"]}
    if set(obj)!=set(expected)|{"agentID","coordinatorID","transferredAt"} or any(obj[k]!=v for k,v in expected.items()):
        raise ValueError("Historical profile transfer mismatch")
    safe_id(obj["agentID"]); safe_id(obj["coordinatorID"]); timestamp(obj["transferredAt"])
    return obj

def message_record(path, pid, aid):
    obj=read(path)
    fields={"id","projectID","agentID","author","body","createdAt"}
    if not fields <= set(obj) or set(obj) - fields - {"coordinatorID","replyTo"}:
        raise ValueError("Unexpected message fields")
    # Swift JSONEncoder omits nil optionals; normalize to the protocol's null.
    obj.setdefault("replyTo",None)
    if uuid_id(obj["id"]) != path.stem or obj["projectID"] != pid or obj["agentID"] != aid:
        raise ValueError("Message recipient/file mismatch")
    if obj["author"] not in ("user","agent"):
        raise ValueError("Invalid message author")
    if obj["replyTo"] is not None:
        uuid_id(obj["replyTo"])
    if obj.get("coordinatorID") is not None:
        safe_id(obj["coordinatorID"])
    txt(obj["body"]); timestamp(obj["createdAt"])
    return obj

def messages(d, pid, aid):
    result=[]
    for path in d.glob("*.json"):
        result.append(message_record(path, pid, aid))
    return sorted(result, key=lambda x:(timestamp(x["createdAt"]), x["id"]))

def pending(ms):
    answered={m["replyTo"] for m in ms if m["author"] == "agent"}
    return [m for m in ms if m["author"] == "user" and m["id"] not in answered]

def delivery_dir(p, aid, create=False):
    return checked_dir(checked_dir(p/"delivery",create)/aid,create)

def delivered(p, m):
    cid=m.get("coordinatorID")
    if not cid: return False
    try:
        receipt=read(delivery_dir(p,m["agentID"])/(m["id"]+".json"))
    except FileNotFoundError:
        return False
    expected={"id":m["id"],"projectID":m["projectID"],"agentID":m["agentID"],"coordinatorID":cid}
    if set(receipt) != set(expected)|{"forwardedAt"} or any(receipt[k]!=v for k,v in expected.items()):
        raise ValueError("Invalid coordinator delivery receipt")
    timestamp(receipt["forwardedAt"])
    return True

def relay_dir(p,aid,create=False):
    return checked_dir(checked_dir(p/"relay",create)/aid,create)

def relayed(p,reply):
    mid=reply["replyTo"]
    cid=reply.get("coordinatorID")
    if not mid or not cid: return False
    try:
        receipt=read(relay_dir(p,reply["agentID"])/(mid+".json"))
    except FileNotFoundError:
        return False
    expected={"id":mid,"projectID":reply["projectID"],"agentID":reply["agentID"],"coordinatorID":cid,"replyID":reply["id"]}
    if set(receipt)!=set(expected)|{"relayedAt"} or any(receipt[k]!=v for k,v in expected.items()):
        raise ValueError("Invalid coordinator relay receipt")
    timestamp(receipt["relayedAt"])
    return True

def activity(p,obj):
    ident=str(uuid.uuid4())
    fraction_text="" if obj["progress"] is None else f" · {obj['progress'] * 100:g}%"
    summary=f"{obj['status']}{fraction_text} · {obj['task'][:300]} — {obj['detail'][:800]}"
    d=checked_dir(checked_dir(p/"activity",True)/obj["id"],True)
    write(d/(ident+".json"),{"id":ident,"projectID":obj["projectID"],"agentID":obj["id"],"summary":summary,"createdAt":now()})

def read_agent_messages(p,pid,aid):
    agent_record(checked_dir(p/"agents")/(aid+".json"),pid,aid)
    d=checked_dir(checked_dir(p/"messages")/aid)
    return d,messages(d,pid,aid)

def require_coordinator(project,obj,aid):
    if project["coordinatorID"]!=aid or obj["role"]!="coordinator":
        raise ValueError("Only the assigned project coordinator may forward or review messages")

def coordinator_fresh(obj):
    age=(dt.datetime.now(dt.timezone.utc)-timestamp(obj["updatedAt"])).total_seconds()
    return obj["status"] in ("working","waiting") and -5 <= age <= 300

def run(a):
    pid=safe_id(a.project)
    if a.command == "register":
        aid=safe_id(a.agent) if a.agent else str(uuid.uuid4())
        p=project_path(a.root,pid,True)
        agents=checked_dir(p/"agents",True)
        msgbase=checked_dir(p/"messages",True)
        checked_dir(p/"delivery",True)
        checked_dir(p/"relay",True)
        record={"id":pid,"name":txt(a.project_name,256),"coordinatorID":None,"updatedAt":now()}
        # Serialize first-project/first-coordinator assignment. Never steal the slot.
        lock=p/".project.lock"
        fd=os.open(lock, os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600)
        import fcntl
        with os.fdopen(fd,"r+") as locked:
            if not stat.S_ISREG(os.fstat(locked.fileno()).st_mode): raise ValueError("Invalid lock")
            fcntl.flock(locked,fcntl.LOCK_EX)
            try:
                existing=project_record(p,pid)
            except FileNotFoundError:
                write(p/"project.json",record)
                existing=record
            if a.role=="coordinator" and existing["coordinatorID"] not in (None,aid):
                prior=existing["coordinatorID"]
                prior_agent=agent_record(agents/(prior+".json"),pid,prior)
                if prior_agent["status"] not in ("done","offline","error"):
                    raise ValueError("Project already has a non-terminal coordinator; register as worker")
            obj={"id":aid,"projectID":pid,"displayName":txt(a.name,256),"provider":txt(a.provider,256),"model":txt(a.model,256),"role":a.role,"status":"working","task":txt(a.task),"detail":txt(a.detail),"progress":None,"updatedAt":now()}
            if a.parent_agent is not None:
                parent=safe_id(a.parent_agent)
                if parent==aid: raise ValueError("An agent cannot be its own parent")
                agent_record(agents/(parent+".json"),pid,parent)
                obj["parentAgentID"]=parent
            if a.kind is not None: obj["kind"]=a.kind
            if a.specialty is not None: obj["specialty"]=txt(a.specialty,256)
            if a.profile is not None:
                profile=profile_record(p,pid,a.profile)
                if a.role!=profile["role"] or ("specialty" in obj and obj["specialty"]!=profile["specialty"]):
                    raise ValueError("Actual registered role/specialty does not match historical profile")
                obj["profileID"]=profile["id"]
                obj["specialty"]=profile["specialty"]
            write(agents/(aid+".json"),obj)
            checked_dir(msgbase/aid,True)
            delivery_dir(p,aid,True)
            relay_dir(p,aid,True)
            if a.role=="coordinator" and existing["coordinatorID"] != aid:
                existing["coordinatorID"]=aid
                existing["updatedAt"]=now()
                write(p/"project.json",existing,replace=True)
            activity(p,obj)
        return obj
    aid=safe_id(a.agent)
    p=project_path(a.root,pid)
    project=project_record(p,pid)
    path=checked_dir(p/"agents")/(aid+".json")
    obj=agent_record(path,pid,aid)
    if a.command in ("profile-inbox","profile-transfer"):
        require_coordinator(project,obj,aid)
        if not coordinator_fresh(obj):
            raise ValueError("An active actual coordinator must assign historical questions")
        if a.command=="profile-inbox":
            result=[]
            try: profiles=checked_dir(p/"profiles")
            except FileNotFoundError: return result
            for profile_path in profiles.glob("*.json"):
                profile_id=safe_id(profile_path.stem)
                profile_record(p,pid,profile_id)
                try: folder=profile_messages_dir(p,profile_id)
                except FileNotFoundError: continue
                for m_path in folder.glob("*.json"):
                    m=profile_message(m_path,pid,profile_id)
                    receipt=profile_transfer(p,m)
                    if receipt is None:
                        result.append(m)
                    else:
                        # Recover an interrupted transfer to the SAME actual agent.
                        target=receipt["agentID"]
                        actual_dir=checked_dir(checked_dir(p/"messages")/target)
                        try: message_record(actual_dir/(m["id"]+".json"),pid,target)
                        except FileNotFoundError: result.append(dict(m,transferPending=receipt))
            return sorted(result,key=lambda m:(timestamp(m["createdAt"]),m["id"]))
        profile_id=safe_id(a.profile)
        profile_record(p,pid,profile_id)
        target=safe_id(a.target)
        agent=agent_record(checked_dir(p/"agents")/(target+".json"),pid,target)
        if agent.get("profileID")!=profile_id or not coordinator_fresh(agent):
            raise ValueError("Choose a fresh actual reviewer registered for this historical profile")
        mid=uuid_id(a.message)
        m=profile_message(profile_messages_dir(p,profile_id)/(mid+".json"),pid,profile_id)
        receipt_path=profile_transfer_dir(p,profile_id,True)/(mid+".json")
        receipt=profile_transfer(p,m)
        assigned={"id":mid,"projectID":pid,"profileID":profile_id,"agentID":target,"coordinatorID":aid,"transferredAt":now()}
        if receipt is None:
            try: write(receipt_path,assigned)
            except FileExistsError: pass
            receipt=profile_transfer(p,m)
        if receipt["agentID"]!=target or receipt["coordinatorID"]!=aid:
            raise ValueError("Question already assigned; cannot reassign to another session")
        # Receipt written first; retries may finish an interrupted copy only to same target.
        d=checked_dir(checked_dir(p/"messages")/target)
        copied={"id":mid,"projectID":pid,"agentID":target,"author":"user","body":m["body"],"createdAt":m["createdAt"],"replyTo":None,"coordinatorID":aid}
        try: write(d/(mid+".json"),copied)
        except FileExistsError:
            if message_record(d/(mid+".json"),pid,target)!=copied:
                raise ValueError("Existing message differs from original profile question")
        return receipt
    if a.command in ("route-enable","route"):
        require_coordinator(project,obj,aid)
        if a.command=="route-enable":
            if a.enabled=="yes" and not coordinator_fresh(obj):
                raise ValueError("Active coordinator must explicitly enable passive routing")
            obj["autoRoute"]=(a.enabled=="yes")
            # Passive routing permission does not imply a work heartbeat.
            write(path,obj,replace=True)
            return {"projectID":pid,"coordinatorID":aid,"autoRoute":obj["autoRoute"]}
        automatic=obj.get("autoRoute",False)
        if not automatic and not coordinator_fresh(obj):
            raise ValueError("Coordinator is stale or terminal; no enabled passive bridge")
        def command(name,**kwargs):
            return run(argparse.Namespace(root=a.root,project=pid,agent=aid,command=name,**kwargs))
        forwards=[]; relays=[]
        for m in command("coordinator-inbox"):
            # Recheck that this is still the assigned coordinator when acting.
            try:
                forwards.append(command("forward",target=m["agentID"],message=m["id"]))
            except FileExistsError:
                if not delivered(p,m): raise
        for reply in command("coordinator-replies"):
            try:
                relays.append(command("relay",target=reply["agentID"],message=reply["replyTo"]))
            except FileExistsError:
                if not relayed(p,reply): raise
        return {"projectID":pid,"coordinatorID":aid,"autoRoute":automatic,"forwarded":forwards,"relayed":relays}
    if a.command == "update":
        prior={k:obj[k] for k in ("task","detail","status","progress")}
        for key in ("task","detail"):
            value=getattr(a,key)
            if value is not None: obj[key]=txt(value)
        if a.status: obj["status"]=a.status
        if a.clear_progress: obj["progress"]=None
        if a.progress is not None: obj["progress"]=fraction(a.progress)
        obj["updatedAt"]=now()
        write(path,obj,replace=True)
        if any(obj[key]!=value for key,value in prior.items()): activity(p,obj)
        return obj
    if a.command in ("coordinator-inbox","coordinator-replies","forward","relay"):
        require_coordinator(project,obj,aid)
        if a.command=="forward":
            target=safe_id(a.target)
            _, ms=read_agent_messages(p,pid,target)
            mid=uuid_id(a.message)
            users=[m for m in pending(ms) if m["id"]==mid and m.get("coordinatorID")==aid]
            if not users:
                raise ValueError("No matching pending message assigned to this coordinator")
            if delivered(p,users[0]):
                raise ValueError("Message already forwarded")
            receipt={"id":mid,"projectID":pid,"agentID":target,"coordinatorID":aid,"forwardedAt":now()}
            write(delivery_dir(p,target,True)/(mid+".json"),receipt)
            return receipt
        if a.command=="relay":
            target=safe_id(a.target)
            _, ms=read_agent_messages(p,pid,target)
            mid=uuid_id(a.message)
            original=next((m for m in ms if m["author"]=="user" and m["id"]==mid and m.get("coordinatorID")==aid and delivered(p,m)),None)
            if original is None:
                raise ValueError("Message was not forwarded by this coordinator")
            replies=[m for m in ms if m["author"]=="agent" and m["replyTo"]==mid and m.get("coordinatorID")==aid]
            if len(replies)!=1: raise ValueError("Expected exactly one actual agent reply")
            reply=replies[0]
            if relayed(p,reply): raise ValueError("Reply already relayed")
            receipt={"id":mid,"projectID":pid,"agentID":target,"coordinatorID":aid,"replyID":reply["id"],"relayedAt":now()}
            write(relay_dir(p,target,True)/(mid+".json"),receipt)
            return receipt
        result=[]
        for agent_path in checked_dir(p/"agents").glob("*.json"):
            target=safe_id(agent_path.stem)
            _, ms=read_agent_messages(p,pid,target)
            if a.command=="coordinator-inbox":
                result.extend(m for m in pending(ms) if m.get("coordinatorID")==aid and not delivered(p,m))
            else:
                originals={m["id"]:m for m in ms if m["author"]=="user" and m.get("coordinatorID")==aid and delivered(p,m)}
                result.extend(m for m in ms if m["author"]=="agent" and m["replyTo"] in originals and m.get("coordinatorID")==aid and not relayed(p,m))
        return sorted(result,key=lambda m:(timestamp(m["createdAt"]),m["id"]))
    d, ms=read_agent_messages(p,pid,aid)
    inbox=[m for m in pending(ms) if delivered(p,m)]
    if a.command=="inbox":
        return inbox
    mid=uuid_id(a.message)
    original=next((m for m in inbox if m["id"]==mid),None)
    if original is None:
        raise ValueError("Message not forwarded and pending for this agent")
    # Deterministic reply UUID prevents double replies to the same user message,
    # even if two cooperating turns race.
    rid=str(uuid.uuid5(uuid.NAMESPACE_URL,f"agent-suite:{pid}:{aid}:{mid}"))
    reply={"id":rid,"projectID":pid,"agentID":aid,"author":"agent","body":txt(a.text),"createdAt":now(),"replyTo":mid,"coordinatorID":original["coordinatorID"]}
    write(d/(rid+".json"),reply)
    return reply

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root",default=os.environ.get("AGENT_SUITE_HOME", str(Path.home()/"Library"/"Application Support"/"Agent Suite")))
    subs=parser.add_subparsers(dest="command",required=True)
    for name in ("register","update","inbox","reply","coordinator-inbox","coordinator-replies","forward","relay", "route-enable","route","profile-inbox","profile-transfer"):
        sub=subs.add_parser(name)
        sub.add_argument("--project",required=True)
        sub.add_argument("--agent",required=name!="register")
        if name=="register":
            for key in ("project-name","name","provider","model","task","detail"):
                sub.add_argument("--"+key,required=True)
            sub.add_argument("--role",choices=ROLE,required=True)
            sub.add_argument("--parent-agent")
            sub.add_argument("--kind",choices=KIND)
            sub.add_argument("--specialty")
            sub.add_argument("--profile",help="Historical reviewer profile claimed only by a new actual session")
        elif name=="update":
            sub.add_argument("--status", choices=STATUS)
            sub.add_argument("--task")
            sub.add_argument("--detail")
            exclusive=sub.add_mutually_exclusive_group()
            exclusive.add_argument("--progress",type=float)
            exclusive.add_argument("--clear-progress",action="store_true")
        elif name=="reply":
            sub.add_argument("--message",required=True)
            sub.add_argument("--text",required=True)
        elif name in ("forward","relay"):
            sub.add_argument("--target",required=True)
            sub.add_argument("--message",required=True)
        elif name=="route-enable":
            sub.add_argument("--enabled",choices=("yes","no"),required=True)
        elif name=="profile-transfer":
            sub.add_argument("--profile",required=True)
            sub.add_argument("--target",required=True)
            sub.add_argument("--message",required=True)
    args=parser.parse_args()
    try:
        result=run(args)
        print(json.dumps(result,ensure_ascii=False,allow_nan=False))
    except (OSError,ValueError,TypeError,KeyError) as e:
        parser.exit(2,f"Agent Suite: {e}\n")

if __name__=="__main__":
    main()
