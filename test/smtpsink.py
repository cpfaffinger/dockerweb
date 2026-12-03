# Minimaler SMTP-Empfaenger fuer den Rauchtest: protokolliert Befehle, Anmeldung und Nachricht,
# nimmt alles an. Aufruf: smtpsink.py <port> <logdatei>
import base64
import socketserver
import sys

OUT = sys.argv[2]


class H(socketserver.StreamRequestHandler):
    def w(self, s):
        self.wfile.write((s + "\r\n").encode())

    def handle(self):
        log = open(OUT, "a")
        self.w("220 sink ESMTP")
        data = False
        while True:
            line = self.rfile.readline()
            if not line:
                break
            t = line.decode(errors="replace").rstrip("\r\n")
            if data:
                if t == ".":
                    data = False
                    log.write("--- ENDE\n")
                    self.w("250 ok")
                else:
                    log.write("    " + t + "\n")
                continue
            u = t.upper()
            if u.startswith("AUTH PLAIN"):
                parts = t.split(" ")
                dec = base64.b64decode(parts[2]).split(b"\0") if len(parts) > 2 else [b"", b"?", b"?"]
                log.write("AUTH PLAIN user=%s password=%r\n" % (dec[1].decode(), dec[2].decode()))
                self.w("235 ok")
                continue
            log.write("C: " + t + "\n")
            if u.startswith("EHLO"):
                self.w("250-sink")
                self.w("250-AUTH PLAIN")
                self.w("250 8BITMIME")
            elif u.startswith("HELO"):
                self.w("250 sink")
            elif u == "DATA":
                data = True
                self.w("354 go")
            elif u == "QUIT":
                self.w("221 bye")
                break
            else:
                self.w("250 ok")
        log.flush()


socketserver.TCPServer.allow_reuse_address = True
socketserver.TCPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
