"""Offline regression for iMCP's C transport, using a local socket pair and fake credentials."""
import socket, ssl, subprocess, sys, tempfile, pathlib, os
from pathlib import Path
src=Path(__file__).resolve().parent
root=src.parent.parent
with tempfile.TemporaryDirectory() as work:
    os.chdir(work)
    compiler = ["xcrun", "clang"] if sys.platform == "darwin" else ["cc"]
    subprocess.run(
        [*compiler, "-Wall", "-Werror", "-I", str(root / "Support/MailSMTP"),
         str(src / "probe.c"), "-lcurl", "-o", "probe"],
        check=True,
    )
    def cert(*opts):
        p=subprocess.run(["openssl",*opts],capture_output=True)
        if p.returncode: raise RuntimeError(p.stderr.decode())
    cert("req","-new","-x509","-sha256","-newkey","rsa:2048","-nodes","-days","1","-subj","/CN=Synthetic CA","-keyout","ca.key","-out","ca.pem")
    cert("req","-new","-newkey","rsa:2048","-nodes","-subj","/CN=127.0.0.1","-keyout","test.key","-out","test.csr")
    Path("ext").write_text("subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\nbasicConstraints=CA:FALSE\n")
    cert("x509","-req","-in","test.csr","-CA","ca.pem","-CAkey","ca.key","-CAcreateserial","-out","test.pem","-days","1","-extfile","ext")
    ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain("test.pem","test.key")
    eml=Path(sys.argv[1]).read_bytes() if len(sys.argv)>1 else b"From: team@example.test\r\nTo: lea@example.test\r\nSubject: Test\r\n\r\nHello\r\n"
    def test(case):
        first, server=socket.socketpair()
        server.settimeout(7)
        tls=case=="implicit"
        host="127.0.0.2" if case=="wrong_host" else "127.0.0.1"
        url="smtps://127.0.0.1:465" if tls else f"smtp://{host}:587"
        if case=="neutral": url+="/client.invalid"
        proc=subprocess.Popen(["./probe",str(first.fileno()),url],stdin=subprocess.PIPE,stderr=subprocess.PIPE,pass_fds=(first.fileno(),))
        first.close()
        proc.stdin.write(eml)
        proc.stdin.close()
        def out(line):
            server.sendall(line+b"\r\n")
        def receive():
            data=bytearray()
            while True:
                b=server.recv(1)
                if not b: raise EOFError()
                data+=b
                if data.endswith(b"\r\n"): return bytes(data[:-2])
                assert len(data)<2000
        received=None
        log=[]
        try:
            if tls: server=ctx.wrap_socket(server,server_side=True)
            out(b'220 synthetic')
            while True:
                line=receive()
                command=line.split(b" ",1)[0].upper()
                log.append(command)
                if command==b'EHLO':
                    if case=='neutral': assert line==b'EHLO client.invalid'
                    out(b'250-server')
                    if not tls:
                        if case!='no_tls': out(b'250-STARTTLS')
                    elif case!='no_auth': out(b'250-AUTH PLAIN')
                    out(b'250 OK')
                elif command==b'STARTTLS':
                    out(b'220 begin')
                    server=ctx.wrap_socket(server,server_side=True)
                    tls=True
                elif command==b'AUTH':
                    assert tls
                    if line==b'AUTH PLAIN':
                        out(b'334 ')
                        receive()
                    if case == "bad_login":
                        out(b"535 denied")
                    elif case == "bare_auth_ok":
                        out(b"235")
                    else:
                        out(b"235 authenticated")
                elif command==b'MAIL':
                    assert tls and b'AUTH' in log and line==b'MAIL FROM:<team@example.test>'
                    out(b'250 sender')
                elif command==b'RCPT':
                    assert line==b'RCPT TO:<lea@example.test>'
                    out(b'550 denied' if case=='refused' else b'250 recipient')
                elif command==b'DATA':
                    out(b'354 go')
                    buf=[]
                    while True:
                        row=receive()
                        if row==b'.': break
                        buf.append(row[1:] if row.startswith(b'..') else row)
                    received=b'\r\n'.join(buf)+b'\r\n'
                    assert received==eml
                    if case=='lost_ack': break
                    out(b'554 rejected' if case=='failed_data' else b'250 accepted')
                elif command==b'QUIT':
                    out(b'221 bye')
                    break
                else: raise ValueError(command)
        except (EOFError,ConnectionError,ssl.SSLError):
            pass
        finally:
            server.close()
            result=proc.wait(timeout=8)
            errors=proc.stderr.read().decode()
        expected = {'bare_auth_ok': 1, 'neutral': 1, 'implicit': 1, 'starttls': 1, 'no_tls': -4, 'wrong_host': -4,
                    'bad_login': -1, 'no_auth': -1, 'refused': -3, 'failed_data': -3, 'lost_ack': 0}
        assert errors.splitlines()[-1] == f"result={expected[case]}", (case, errors)
        ok=case in ('implicit','starttls','neutral','bare_auth_ok')
        assert result==(0 if ok else 1), (case, result,log,errors)
        assert (received is not None)==(ok or case in ('failed_data','lost_ack')), (case,log,errors)
        if case in ('wrong_host','no_tls'): assert b'AUTH' not in log and b'MAIL' not in log
        assert log.count(b'DATA')<=1
        print("PASS",case,errors.splitlines()[-1],flush=True)
    for scenario in [
        'starttls', 'neutral', 'implicit', 'bare_auth_ok', 'no_tls', 'wrong_host',
        'bad_login', 'refused', 'failed_data', 'lost_ack', 'no_auth',
    ]:
        test(scenario)
