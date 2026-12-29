"""Drives the stand-in from main.swift as Claude Code would, and checks what is left. Run by scripts/test-mcp-process.sh."""
import json, os, signal, subprocess, sys, time

work = sys.argv[1]
program = os.path.join(work, "mcp-process")
failures = []


def check(condition, what):
    print(("ok   " if condition else "FAIL ") + what)
    if not condition:
        failures.append(what)


def message(id, method, params=None):
    body = {"jsonrpc": "2.0", "id": id, "method": method}
    if params is not None:
        body["params"] = params
    return (json.dumps(body) + "\n").encode()


START = message(1, "initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "check", "version": "1"}})


def call(id, data, wait):
    return message(id, "tools/call", {"name": "slow_request", "arguments": {"data": data, "file": big, "wait": wait}})


def start():
    return subprocess.Popen([program, "--mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def workers():
    found = subprocess.run(["pgrep", "-f", program + " --mcp"], capture_output=True, text=True).stdout.split()
    return [int(pid) for pid in found]


def wait_gone(limit=30):
    end = time.time() + limit
    while time.time() < end:
        if not workers():
            return True
        time.sleep(0.1)
    return False


def only_protocol(out, what):
    lines = [line for line in out.decode(errors="replace").split("\n") if line]
    fine = all(json.loads(line).get("jsonrpc") == "2.0" for line in lines)
    check(fine, what + ": stdout holds only protocol messages")
    return [json.loads(line) for line in lines]


def data_folder(name):
    """A data folder as the open app leaves it: with its request folder, closed to others."""
    data = os.path.join(work, name)
    outgoing = os.path.join(data, "Outgoing.noindex")
    os.makedirs(outgoing)
    os.chmod(outgoing, 0o700)
    return data


def left(data):
    return os.listdir(os.path.join(data, "Outgoing.noindex"))


big = os.path.join(work, "big.bin")
with open(big, "wb") as file:
    file.write(os.urandom(1 << 20) * 300)

# 1. SIGKILL of the first process before and while copying, then Claude closes the input.
for case, wait in (("killed before it began", 600), ("killed while copying", 0)):
    data = data_folder("kill-%d" % wait)
    process = start()
    process.stdin.write(START + call(2, data, wait))
    process.stdin.flush()
    time.sleep(0.3)
    process.kill()
    process.stdin.close()
    check(wait_gone(), case + ": the second process ends")
    check(left(data) == [], case + ": no copy and no request is left (%s)" % left(data))

# 2. The input closes while a request is written: it is finished and answered, the next one never begins.
data = data_folder("closed")
process = start()
process.stdin.write(START + call(2, data, 0) + call(3, data, 0))
process.stdin.close()
out, err = process.communicate(timeout=60)
answers = only_protocol(out, "input closed")
check([answer.get("id") for answer in answers] == [1, 2], "input closed: the call that had begun is answered, the next one never begins")
content = answers[-1].get("result", {}).get("structuredContent", {}) if answers else {}
check(content.get("files") == 1 and content.get("cancelled") is True, "input closed: the request was whole and taken back (%s)" % content)
check(left(data) == [] and wait_gone(), "input closed: nothing is left, the second process ends")

# 3. SIGINT, then SIGTERM after 100 ms and SIGKILL, as Claude Code does: the request is not left half written.
data = data_folder("signals")
process = start()
process.stdin.write(START + call(2, data, 100))
process.stdin.flush()
time.sleep(0.3)
process.send_signal(signal.SIGINT)
time.sleep(0.1)
process.send_signal(signal.SIGTERM)
time.sleep(0.4)
process.kill()
process.stdin.close()
check(wait_gone(), "signals: the second process ends")
check(left(data) == [], "signals: nothing is left")

# 4. Three programs write requests into one folder at once.
data = data_folder("three")
processes = [start() for _ in range(3)]
for process in processes:
    process.stdin.write(START + call(2, data, 0))
    process.stdin.close()
files = 0
for number, process in enumerate(processes):
    out, err = process.communicate(timeout=60)
    for answer in only_protocol(out, "writer %d" % number):
        files += answer.get("result", {}).get("structuredContent", {}).get("files", 0)
check(files == 3, "three writers: each request was whole (%d files)" % files)
check(left(data) == [], "three writers: nothing is left")

# 5. Nothing but protocol on stdout, whatever comes in.
process = start()
noise = START + b"not json\n" + bytes(range(256)) + b"\n" + b"\xff\xfe\n" + b"[]\n" + b"{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/list\"}\n"
out, err = process.communicate(noise, timeout=30)
only_protocol(out, "noise")

print("%d failed" % len(failures) if failures else "all passed")
sys.exit(1 if failures else 0)
