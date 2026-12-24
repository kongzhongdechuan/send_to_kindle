from pathlib import Path
import subprocess

def connect(port):
    # Only the read-only HTTP service goes through this connection. No user keys.
    return subprocess.Popen([
        '/usr/bin/ssh', '-F', '/dev/null', '-T', '-o', 'BatchMode=yes',
        '-o', 'IdentityAgent=none', '-o', 'IdentityFile=none', '-o', 'IdentitiesOnly=yes',
        '-o', 'StrictHostKeyChecking=yes', '-o', 'HostKeyAlgorithms=ssh-ed25519',
        '-o', 'UserKnownHostsFile=known_hosts',
        '-o', 'ExitOnForwardFailure=yes', '-o', 'ConnectTimeout=12',
        '-o', 'ServerAliveInterval=20', '-o', 'ServerAliveCountMax=3',
        '-R', '80:127.0.0.1:%d' % port, 'nokey@localhost.run', '--', '--output', 'json'
    ], cwd=Path(__file__).resolve().parent, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
