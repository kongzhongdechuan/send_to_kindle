"""Local integration test. No tunnel, cloud account or real books required."""
import http.client
import json
from pathlib import Path
import sys
import tempfile
import time
from unittest.mock import patch
from urllib.parse import quote

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'Web'))
import share


class LocalTunnel:
    stdout = [json.dumps(dict(type='run.localhost.tunnel.registered', data=dict(address='test.app.lhr.life')))]

    def poll(self):
        return 0


def request(server, path, method='GET', expected=200, body=None, name=None, origin=None):
    conn = http.client.HTTPConnection('127.0.0.1', server.server_port, timeout=5)
    headers = {'Origin': origin or 'http://127.0.0.1:%d' % server.server_port}
    if name:
        headers['X-Book-Name'] = quote(name)
    conn.request(method, path, body=body, headers=headers)
    response = conn.getresponse()
    data = response.read()
    conn.close()
    assert response.status == expected, (method, path, response.status)
    return data, response.headers


with tempfile.TemporaryDirectory() as directory, patch.object(share, 'connect', return_value=LocalTunnel()), \
        patch.object(share.subprocess, 'Popen', return_value=LocalTunnel()):
    session = share.Session(Path(directory))
    admin = share.serve(share.Admin, session)
    key = session.key + '/'
    try:
        assert '生成公网链接'.encode() in request(admin, key)[0]
        request(admin, '/', expected=404)
        request(admin, key+'stop', 'POST', 404, origin='https://foreign.example')
        for name in ['x.epub', '../a.mobi', 'n.pdf', 'q.azw', 'x.txt']:
            request(admin, key+'add', 'POST', 400, b'book', name)
        request(admin, key+'add', 'POST', 400, b'', 'empty.mobi')
        samples = [('三体 <1>.MOBI', b'abcd'), ('中文 & 空格.AzW3', b'azw3'*4200000)]
        for name, content in samples:
            request(admin, key+'add', 'POST', body=content, name=name)
        response = json.loads(request(admin, key+'start', 'POST')[0])
        assert response['url'] == 'https://test.app.lhr.life' + session.prefix
        public = session.public
        page = request(public, session.prefix)[0].decode()
        assert '三体 &lt;1&gt;' in page and '中文 &amp; 空格' in page
        for path in ('/', key, key+'status', '/index.html', '/../../README.md', session.prefix+'/'):
            request(public, path, expected=404)
        request(public, key+'add', 'POST', 501, b'book', 'book.mobi')
        def progress(index):
            return json.loads(request(admin, key+'status')[0])['transfers'][index]

        def wait_for(index, predicate):
            end = time.monotonic() + 3
            while time.monotonic() < end:
                rows = progress(index)
                if predicate(rows):
                    return rows
                time.sleep(0.02)
            raise AssertionError(rows)

        for index, (path, (name, content)) in enumerate(zip(session.files, samples)):
            assert path in page
            head, headers = request(public, path, 'HEAD')
            assert not head and int(headers['Content-Length']) == len(content)
            assert headers['Content-Type'] == share.MIME[name.split('.')[-1].lower()]
            assert progress(index) == []
            if index == 1:
                # Keep two sockets open without consuming their bodies to force backpressure.
                downloads = []
                for _ in range(2):
                    conn = http.client.HTTPConnection('127.0.0.1', public.server_port, timeout=5)
                    conn.request('GET', path)
                    downloads.append((conn, conn.getresponse()))
                rows = wait_for(index, lambda rows: len(rows) == 2 and all(t['sent'] for t in rows))
                assert all(t['state'] == 'sending' and t['sent'] < t['total'] == len(content) for t in rows)
                for conn, body in downloads:
                    body.close()
                    conn.close()
                wait_for(index, lambda rows: len(rows) == 1 and rows[0]['state'] == 'interrupted')
            assert request(public, path)[0] == content
            expected = [dict(sent=len(content), total=len(content), state='sent')]
            wait_for(index, lambda rows: rows == expected)
        print('PASS: concurrent progress, HEAD ignored, cancellation, retry and completion')
        session.deadline = time.time() - 1
        request(public, session.prefix, expected=404)
        request(public, path, expected=404)
        old = session.prefix
        assert json.loads(request(admin, key+'stop', 'POST')[0])['transfers'] == []
        assert not session.transfers
        assert not session.active and old != session.prefix and not list(Path(directory).iterdir())
        try:
            request(public, old)
        except ConnectionRefusedError:
            pass
        else:
            raise AssertionError('Download server still active')
        print('PASS: file validation, private controls, read-only downloads, byte equality, expiry and cleanup')
    finally:
        admin.shutdown()
        admin.server_close()
        session.clear()
