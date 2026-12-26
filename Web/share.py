"""One-hour book sharing. The SSH tunnel only reaches the read-only listener."""
import html
import json
import os
import queue
import re
import secrets
import shutil
import signal
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import quote, unquote

from tunnel import connect

HERE = Path(__file__).resolve().parent
MIME = {'mobi': 'application/x-mobipocket-ebook', 'azw3': 'application/vnd.amazon.mobi8-ebook'}
LIFETIME = 3600


class Handler(BaseHTTPRequestHandler):
    server_version = 'KindleShelf'
    sys_version = ''
    timeout = 30

    def log_message(self, *args):
        pass  # URLs contain private links.

    def headers_for(self, status, mime, length):
        self.send_response(status)
        self.send_header('Content-Type', mime)
        self.send_header('Content-Length', str(length))
        self.send_header('Cache-Control', 'private, no-store, max-age=0')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.send_header('X-Robots-Tag', 'noindex, nofollow, noarchive')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('X-Frame-Options', 'DENY')
        self.send_header('Content-Security-Policy',
                         "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'; " +
                         ("connect-src 'self'; script-src 'unsafe-inline'" if isinstance(self, Admin) else "form-action 'none'"))

    def reply(self, body='找不到该页面或分享已结束。', status=404, mime='text/plain; charset=utf-8'):
        data = body.encode()
        self.headers_for(status, mime, len(data))
        self.end_headers()
        if self.command != 'HEAD':
            self.wfile.write(data)

    def page(self, body):
        self.reply(body, 200, 'text/html; charset=utf-8')


class Download(Handler):
    def do_GET(self):
        session = self.server.session
        if time.time() >= session.deadline or not session.active:
            return self.reply()
        path = self.path.partition('?')[0]
        if path == session.prefix:
            return self.page(session.page)
        # KPW3 selects the old KF8 MIME type for the same AZW3 attachment.
        legacy = path.startswith(session.prefix + '/kpw3-') and path.endswith('.azw3')
        filename = path.rsplit('/', 1)[-1]
        if legacy:
            path = session.prefix + '/book-' + path[len(session.prefix + '/kpw3-'):]
        item = session.files.get(path)
        if not item:
            return self.reply()
        name, file, size = item
        try:
            source = file.open('rb')
        except OSError:
            return self.reply()
        with source:
            self.headers_for(200, 'application/x-mobi8-ebook' if legacy else MIME[file.suffix[1:]], size)
            disposition = 'attachment; filename="' + filename + '"'
            if not legacy and re.search(r'iPhone|iPad|Macintosh', self.headers.get('User-Agent', '')):
                disposition += "; filename*=UTF-8''" + quote(name, safe='')
            self.send_header('Content-Disposition', disposition)
            self.end_headers()
            if self.command == 'HEAD':
                return
            transfer = dict(sent=0, total=size, state='sending')
            session.record(path, transfer)
            sent = 0
            try:
                while (sent < size and session.active and self.server is session.public
                       and time.time() < session.deadline):
                    block = source.read(min(128 * 1024, size - sent))
                    if not block:
                        break
                    self.wfile.write(block)
                    sent += len(block)
                    with session.progress_lock:
                        transfer['sent'] = sent
            except OSError:
                pass
            finally:
                session.record(path, transfer, 'sent' if sent == size else 'interrupted')

    do_HEAD = do_GET


def serve(handler, session):
    server = ThreadingHTTPServer(('127.0.0.1', 0), handler)
    server.session = session
    threading.Thread(target=server.serve_forever, args=(0.15,), daemon=True).start()
    return server


class Session:
    def __init__(self, directory):
        self.directory = directory
        self.lock = threading.Lock()
        self.key = '/' + secrets.token_urlsafe(24)
        self.prefix = '/' + secrets.token_hex(5)
        self.files = {}
        self.progress_lock = threading.Lock()
        self.transfers = {}
        self.active = False
        self.deadline = time.time() + LIFETIME
        self.tunnel = self.public = self.awake = None
        self.url = ''
        self.error = ''

    def record(self, path, transfer, state='sending'):
        # Track simultaneous requests separately and retain only the last result per file.
        with self.progress_lock:
            if not self.active or path not in self.files:
                return
            transfer['state'] = state
            current = self.transfers.get(path, [])
            self.transfers[path] = [t for t in current if t['state'] == 'sending'] + [transfer]

    def start(self):
        rows = []
        for path, (name, file, size) in self.files.items():
            compat = ''
            if file.suffix == '.azw3':
                compat = ' <a href="%s">KPW3 下载 AZW3</a>' % path.replace('/book-', '/kpw3-')
            rows.append('<article><h2>%s</h2><a href="%s">下载 %s · %s</a>%s</article>' % (
                html.escape(name.rsplit('.', 1)[0]), path, file.suffix[1:].upper(),
                '%.1f MB' % (size/1048576) if size >= 1048576 else '%d KB' % ((size+1023)//1024), compat))
        self.page = (HERE/'download.html').read_text().replace('BOOK_COUNT', str(len(rows))).replace('BOOK_ROWS', ''.join(rows))
        self.public = serve(Download, self)
        def monitor(proc, found):
            for line in proc.stdout:
                if not line.startswith('{'):
                    continue
                try:
                    message = json.loads(line)
                    if message['type'] == 'run.localhost.tunnel.registered':
                        host = message['data']['address']
                        if re.fullmatch(r'[a-z0-9-]+(?:\.app)?\.(?:lhr\.life|localhost\.run)', host):
                            if self.tunnel is proc:
                                self.url = 'https://' + host + self.prefix
                                found.put(host)
                except (ValueError, KeyError, TypeError):
                    continue
            found.put(None)
        # A transient SSH handshake failure can happen before the first address.
        for attempt in range(2):
            found = queue.Queue()
            self.tunnel = connect(self.public.server_port)
            threading.Thread(target=monitor, args=(self.tunnel, found), daemon=True).start()
            try:
                if found.get(timeout=25):
                    break
            except queue.Empty:
                self.tunnel.kill()
            self.tunnel.wait()
        else:
            raise OSError('无法连接临时服务')
        self.deadline = time.time() + LIFETIME
        self.awake = subprocess.Popen(['/usr/bin/caffeinate', '-i', '-w', str(os.getpid()), '-t', str(LIFETIME)])
        self.active = True

    def clear(self):
        self.active = False
        with self.progress_lock:
            self.transfers.clear()
        for proc in (self.tunnel, self.awake):
            if proc and proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
        self.tunnel = self.awake = None
        self.url = ''
        if self.public:
            self.public.shutdown()
            self.public.server_close()
            self.public = None
        for _, file, _ in self.files.values():
            file.unlink(missing_ok=True)
        self.files.clear()
        self.prefix = '/' + secrets.token_hex(5)
        self.deadline = time.time() + LIFETIME


class Admin(Handler):
    def local(self):
        return self.headers.get('Host') == '127.0.0.1:%d' % self.server.server_port

    def status(self, session):
        with session.progress_lock:
            transfers = [[t.copy() for t in session.transfers.get(path, [])] for path in session.files]
        self.reply(json.dumps(dict(url=session.url, until=int(session.deadline * 1000),
                                   names=[name for name, _, _ in session.files.values()],
                                   transfers=transfers,
                                   error=session.error)), 200, 'application/json')

    def do_GET(self):
        session = self.server.session
        if not self.local():
            return self.reply()
        if self.path == session.key + '/':
            return self.page((HERE/'index.html').read_text())
        if self.path == session.key + '/status':
            with session.lock:
                return self.status(session)
        self.reply()

    def do_POST(self):
        session = self.server.session
        if not self.local() or self.headers.get('Origin') != 'http://' + self.headers.get('Host'):
            return self.reply()
        with session.lock:
            if self.path == session.key + '/stop':
                session.clear()
                session.error = ''
                return self.status(session)
            if session.active:
                return self.reply('请先停止当前分享。', 409)
            if self.path == session.key + '/add':
                name = unquote(self.headers.get('X-Book-Name', ''))
                ext = name.rsplit('.', 1)[-1].lower()
                size = self.headers.get('Content-Length', '')
                if (ext not in MIME or not re.fullmatch(r'[^/\\\x00-\x1f]{1,255}\.[a-zA-Z0-9]+', name)
                        or not re.fullmatch('[1-9][0-9]{0,11}', size)):
                    return self.reply('请添加非空的 MOBI 或 AZW3 文件。', 400)
                if int(size) > shutil.disk_usage(session.directory).free - 32*1024*1024:
                    return self.reply('Mac 剩余空间不足，无法创建临时副本。', 400)
                file = session.directory / ('book-' + secrets.token_hex(5) + '.' + ext)
                try:
                    with file.open('xb') as target:
                        remaining = int(size)
                        while remaining:
                            block = self.rfile.read(min(remaining, 131072))
                            if not block:
                                raise OSError('Incomplete file')
                            target.write(block)
                            remaining -= len(block)
                except OSError:
                    file.unlink(missing_ok=True)
                    return self.reply('读取书籍失败，请重新选择。', 400)
                session.files[session.prefix + '/' + file.name] = (name, file, int(size))
                session.error = ''
                session.deadline = time.time() + LIFETIME
                return self.status(session)
            if self.path == session.key + '/start' and session.files:
                try:
                    session.start()
                except OSError:
                    session.clear()
                    return self.reply('公网连接失败，请检查网络后重试。', 503)
                return self.status(session)
            self.reply()


def main():
    stop = threading.Event()
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda *_: stop.set())
    with tempfile.TemporaryDirectory(prefix='KindleShelf-') as tmp:
        session = Session(Path(tmp))
        admin = serve(Admin, session)
        address = 'http://127.0.0.1:%d%s/' % (admin.server_port, session.key)
        print('本机选书页面（请勿转发）\n' + address + '\n请保持此窗口打开，按 Control + C 退出。', flush=True)
        subprocess.run(['/usr/bin/open', address], check=False)
        try:
            while not stop.wait(1):
                with session.lock:
                    if session.files and time.time() >= session.deadline:
                        session.clear()
                        session.error = '分享已到期，临时副本已删除。'
                    elif session.active and session.tunnel.poll() is not None:
                        session.clear()
                        session.error = '公网连接中断，请重新选书并生成链接。'
        finally:
            admin.shutdown()
            admin.server_close()
            with session.lock:
                session.clear()


if __name__ == '__main__':
    main()
