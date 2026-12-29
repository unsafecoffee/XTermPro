"""Ephemeral loopback-only lab. No system users, command execution, or external forwarding."""
from pathlib import Path
import itertools, re, weakref
from urllib.parse import quote
import asyncio, asyncssh, sys, os, threading, logging, secrets, socket, signal
if os.environ.get("XTP_TRACE"):
    logging.basicConfig(level=logging.DEBUG)
from pyftpdlib.authorizers import DummyAuthorizer
from pyftpdlib.handlers import FTPHandler
from pyftpdlib.servers import FTPServer
from pyftpdlib.ioloop import IOLoop
from pyftpdlib.log import config_logging
root=Path(sys.argv[1]).resolve()
root.mkdir(mode=0o700,parents=True,exist_ok=True)
data=root/"remote"
data.mkdir(exist_ok=True)
(data/"notes.txt").write_text("a small file\n", encoding="utf8")
(data/"目录").mkdir(exist_ok=True)
(data/"目录"/"hello world").write_text("你好，XTerm Pro",encoding="utf8")
password=secrets.token_hex(16)
(root/"password").write_text(password)
userkey=asyncssh.generate_private_key("ssh-rsa")
(root/"user_key").write_bytes(userkey.export_private_key("pkcs8-pem",passphrase=password))
(root/"agent_key").write_bytes(userkey.export_private_key("openssh"))
(root/"user_key.pub").write_bytes(userkey.export_public_key())
(root/"otp").write_text(secrets.token_hex(8))
with socket.socket() as fwd:
    fwd.bind(("127.0.0.1",0))
    forwardPort=fwd.getsockname()[1]
    (root/"forward").write_text(str(forwardPort))
class Files(asyncssh.SFTPServer):
    async def scandir(self, path):
        # Send a real directory over SFTP without creating 50,001 disk files.
        if path == b"/xtp-test-many":
            attrs = asyncssh.SFTPAttrs(size=1024, permissions=0o100600)
            for index in range(50001):
                name = f"service{index}.log".encode()
                yield asyncssh.SFTPName(name, name, attrs)
            return
        async for entry in super().scandir(path):
            yield entry

    async def read(self, file_obj, offset, size):
        if os.fsdecode(file_obj.name).endswith("/slow-cancel.log"):
            await asyncio.sleep(0.015)
        # Some SFTP servers legally return a short read before EOF.
        if os.fsdecode(file_obj.name).endswith("/limited-blocks"):
            size = min(size, 7301)
        block = super().read(file_obj, offset, size)
        if os.fsdecode(file_obj.name).endswith("/metered-ordered.log"):
            with (root / "payload-count").open("a") as meter:
                meter.write(str(len(block)) + "\n")
        return block
class Server(asyncssh.SSHServer):
    def begin_auth(self,u):return True
    def password_auth_supported(self):return True
    def validate_password(self,u,p):return u=="tester" and secrets.compare_digest(p,password)
    def public_key_auth_supported(self):return True
    def validate_public_key(self,u,key):return u=="key" and key.export_public_key()==userkey.export_public_key()
    def kbdint_auth_supported(self):return True
    def get_kbdint_challenge(self,u,*_):
        if u != "otp":return False
        return ("","", "en-US",[("Verification code: ",False)])
    def validate_kbdint_response(self,u,responses):return u=="otp" and list(responses)==[(root/"otp").read_text()]
    def connection_requested(self,*_):return False
    def server_requested(self,host,port):return host=="127.0.0.1" and port==forwardPort
terminals = weakref.WeakKeyDictionary()
shell_ids = itertools.count(3001)

async def proc(p):
    # Model PTYs per authenticated SSH transport. No client command is executed.
    shell_dirs = terminals.setdefault(p.channel.get_connection(), {})
    cwd = "/"
    marker = None
    if p.command and "# xtp-tab-directory" in p.command:
        wanted = re.search(r"wanted=(\d+)", p.command)
        others = re.search(r'ignored=" ([0-9 ]*) "', p.command)
        if not wanted or not others:
            p.exit(1)
            return
        pid = int(wanted[1])
        excluded = [int(n) for n in others[1].split()]
        matches = [n for n in shell_dirs if (n == pid if pid else n not in excluded)]
        if len(matches) != 1:
            p.exit(1)
            return
        p.stdout.write("\0XTP-PWD\0%d\0%s\0" % (matches[0], shell_dirs[matches[0]]))
        p.exit(0)
        return
    if p.command and p.command.startswith("exec /bin/sh -c ") and "]6315;" in p.command:
        encoded = re.search(r'd=\$\(printf "%b" "((?:\\0[0-7]{3})+)"\)', p.command)
        marker = re.search(r']6315;([0-9A-F-]{36});', p.command)
        if not encoded or not marker:
            p.exit(1)
            return
        cwd = bytes(int(v, 8) for v in re.findall(r"\\0([0-7]{3})",encoded[1])).decode("utf8")
        if cwd not in shell_dirs.values():
            p.exit(72)
            return
    elif p.command is not None:
        if p.command==":":p.exit(0)
        elif p.command=="fixture exit":p.stderr.write("exit fixture\n");p.exit(23)
        elif p.command=="fixture disconnect":p.channel.get_connection().abort()
        elif p.command=="fixture slow":await asyncio.sleep(3);p.exit(0)
        elif p.command.startswith("echo "):p.stdout.write(p.command[5:]+"\n");p.exit(0)
        elif p.command.startswith("df -Pk "):p.stdout.write("21740390\n");p.exit(0)
        elif "xtp-stats" in p.command:
            # The terminal bar and monitor can sample within the same second.
            # Use one high-resolution clock for both cumulative CPU counters.
            ticks = int(asyncio.get_running_loop().time() * 1000)
            p.stdout.write(f"XT|CPU|{ticks*100}|{ticks*76}\nXT|MEM|800|320\nXT|DISK|1000|400\nXT|LOAD|0.21 0.14 0.10\nXT|UP|3600\n")
            p.exit(0)
        elif p.command=="pwd":p.stdout.write("/\n");p.exit(0)
        else:p.stderr.write("Fixture: command is not implemented\n");p.exit(1)
        return
    sid = next(shell_ids)
    shell_dirs[sid] = cwd
    if marker:
        p.stdout.write("\033]6315;%s;%d\007" % (marker[1], sid))
    p.stdout.write("\033]7;file://127.0.0.1"+quote(cwd)+"\007XTerm Pro lab\n")
    while not p.stdin.at_eof():
        p.stdout.write("tester@lab:~$ ")
        while True:
            try:
                line=await p.stdin.readline()
                break
            except asyncssh.TerminalSizeChanged:
                continue
        if not line or line.strip()=="exit":break
        if line.strip() in ("fixture page-keys", "fixture wheel-zoom"):
            # A pager selects application cursor keys and receives window
            # size changes interleaved with input when the user zooms.
            wheel = line.strip() == "fixture wheel-zoom"
            label = "wheel-zoom" if wheel else "page-keys"
            p.channel.set_line_mode(False)
            if wheel:
                p.stdout.write("\033[?1049h\033[?1h")
            p.stdout.write(label + " ready\n")
            try:
                raw = ""
                while len(raw) < (7 if wheel else 9):
                    try:
                        raw += await p.stdin.readexactly(1)
                    except asyncssh.TerminalSizeChanged:
                        continue
                if wheel:
                    p.stdout.write("\033[?1l\033[?1049l")
                p.stdout.write(label + " " + raw.encode().hex() + "\n")
            finally:
                p.channel.set_line_mode(True)
        elif line.strip() == "cd /silent":
            shell_dirs[sid] = "/silent"
        elif line.strip().startswith("cd /"):
            shell_dirs[sid] = line.strip()[3:]
            p.stdout.write("\033]7;file://127.0.0.1"+quote(shell_dirs[sid])+"\007")
        elif line.strip() == "pwd":
            p.stdout.write(shell_dirs[sid]+"\n")
        else:
            p.stdout.write("reply: "+line.strip()+"\n")
    shell_dirs.pop(sid, None)
    p.exit(0)
def ftp():
    config_logging(level=logging.ERROR)
    a=DummyAuthorizer()
    a.add_user('tester',password,str(data),perm="elradfmwMT")
    FTPHandler.authorizer=a
    # CWD in pyftpdlib briefly changes the process working directory.
    # All three listeners must use the same event loop so CWD and RMD
    # cannot interleave. Data transfers remain concurrent.
    loop=IOLoop()
    listeners=[]
    if os.environ.get("XTP_TLS"):
        import tls
        listeners.extend(tls.start(root,a,loop))
    s=FTPServer(("127.0.0.1",0),FTPHandler,ioloop=loop)
    listeners.append(s)
    (root/"ftp").write_text(str(s.socket.getsockname()[1]))
    s.serve_forever(timeout=.5,handle_exit=False)
async def binary(p):
    # Only these two exact requests are accepted. No remote input is evaluated.
    base=Path(__file__).resolve().parents[2]/".build"/"lab"
    ops={
        "cd '/' && exec rz -b -p -q": [str(base/"lrz"),"-b","-p","-q"],
        "cd '/' && exec sz -b -q -- '通道 test.bin'": [str(base/"lsz"),"-b","-q","--","通道 test.bin"]
    }
    if p.command not in ops:
        p.exit(1)
        return
    child=await asyncio.create_subprocess_exec(*ops[p.command],cwd=root/"zbinary",
        stdin=asyncio.subprocess.PIPE,stdout=asyncio.subprocess.PIPE,stderr=asyncio.subprocess.DEVNULL)
    try:
        await p.redirect(stdin=child.stdin,stdout=child.stdout,send_eof=False)
        code=await asyncio.wait_for(child.wait(),15)
        p.exit(code)
        await p.wait_closed()
    finally:
        if child.returncode is None:
            child.kill()
            await child.wait()
async def main():
    stopped = asyncio.Event()
    for event in (signal.SIGTERM, signal.SIGINT):
        asyncio.get_running_loop().add_signal_handler(event, stopped.set)
    key=asyncssh.generate_private_key("ssh-ed25519")
    # The concurrent suite can exceed AsyncSSH's probabilistic limit of
    # ten pending handshakes. Keep this disposable listener deterministic
    # and exercise loss before key exchange on its own loopback port.
    sock=await asyncssh.create_server(Server,'127.0.0.1',0,server_host_keys=[key],process_factory=proc,
        sftp_factory=lambda c:Files(c,chroot=str(data)),allow_scp=True,max_startups=48)
    async def close_early(reader,writer):
        try:
            await asyncio.wait_for(reader.readline(),3)
        finally:
            writer.close()
            await writer.wait_closed()
    unavailable=await asyncio.start_server(close_early,"127.0.0.1",0)
    (root/"unavailable").write_text(str(unavailable.sockets[0].getsockname()[1]))
    port=sock.get_port()
    sockets = [sock,unavailable]
    other = asyncssh.generate_private_key("ssh-ed25519")
    (root/"different_host").write_bytes(f"[127.0.0.1]:{port} ".encode()+other.export_public_key())
    (root/"known_hosts").write_bytes(f"[127.0.0.1]:{port} ".encode()+key.export_public_key())
    if os.environ.get("XTP_Z"):
        (root/"zbinary").mkdir()
        zs=await asyncssh.create_server(Server,'127.0.0.1',0,server_host_keys=[key],process_factory=binary,encoding=None,line_editor=False)
        sockets.append(zs)
        (root/"zhost").write_bytes(f"[127.0.0.1]:{zs.get_port()} ".encode()+key.export_public_key())
        (root/"zport").write_text(str(zs.get_port()))
    (root/"port").write_text(str(port))
    await stopped.wait()
    for item in sockets:
        item.close()
    await asyncio.gather(*(item.wait_closed() for item in sockets))
if __name__=="__main__":
    os.umask(0o077)
    threading.Thread(target=ftp,daemon=True).start()
    asyncio.run(main())
