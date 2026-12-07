import argparse
import json
import os
import shutil
import threading
import time
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


APK_NAME = 'huevia-0.31.2-dev-247-android-arm64.apk'
APK_PATH = Path('/var/www/huevia-downloads') / APK_NAME
APK_BYTES = 54019098
DOWNLOAD_PATH = '/downloads/' + APK_NAME
COS_REDIRECT = '/preset-library/next/releases/866a9044-e217-49f8-a14f-19349a904c67/file'
TRAFFIC_LIMIT = 85 * 1024**3
STATE_PATH = Path('/var/lib/huevia-download-router/traffic.json')


def billing_cycle(now):
    start = now.replace(day=18, hour=12, minute=5, second=9, microsecond=0)
    if now < start:
        start = (start.replace(day=1) - timedelta(days=1)).replace(day=18)
    return start.isoformat()


class TrafficMeter:
    def __init__(self, path, interface):
        self.path = path
        self.counter = Path('/sys/class/net') / interface / 'statistics/tx_bytes'
        self.boot = Path('/proc/sys/kernel/random/boot_id').read_text().strip()
        self.lock = threading.Lock()

    def save(self, state):
        pending = self.path.with_suffix('.pending')
        with pending.open('w') as output:
            json.dump(state, output)
            output.flush()
            os.fsync(output.fileno())
        pending.replace(self.path)

    def measure(self, *, initial_bytes=None):
        with self.lock:
            cycle = billing_cycle(datetime.now(timezone.utc))
            transmitted = int(self.counter.read_text())
            if initial_bytes is not None:
                if self.path.exists() or initial_bytes < 0:
                    raise ValueError('Cannot initialize the existing traffic meter')
                used = initial_bytes
            else:
                last = json.loads(self.path.read_text())
                if last['cycle'] > cycle:
                    raise ValueError('The clock moved into an earlier billing cycle')
                delta = transmitted
                if last['boot'] == self.boot and transmitted >= last['counter']:
                    delta -= last['counter']
                used = (last['used'] if last['cycle'] == cycle else 0) + delta
            self.save({'cycle': cycle, 'boot': self.boot, 'counter': transmitted, 'used': used})
            return used

    def poll(self):
        while True:
            try:
                self.measure()
            except (OSError, ValueError, KeyError, TypeError) as error:
                print(f'Traffic measure unavailable: {type(error).__name__}', flush=True)
            time.sleep(60)


class DownloadHandler(BaseHTTPRequestHandler):
    def reply(self, status, size=0):
        self.send_response(status)
        self.send_header('Content-Length', str(size))
        self.send_header('Cache-Control', 'no-store')
        if status == 307:
            self.send_header('Location', COS_REDIRECT)
        elif status == 200:
            self.send_header('Content-Type', 'application/vnd.android.package-archive')
            self.send_header('Content-Disposition', 'attachment; filename=' + APK_NAME)
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('X-Huevia-Download-Origin', 'lighthouse')
        self.end_headers()

    def download(self, *, body):
        if self.path.split('?', 1)[0] != DOWNLOAD_PATH:
            self.reply(404)
            return
        if not body:
            if APK_PATH.is_file() and APK_PATH.stat().st_size == APK_BYTES:
                self.reply(200, APK_BYTES)
            else:
                self.reply(307)
            return
        if self.headers.get('Range') or not self.server.slot.acquire(blocking=False):
            self.reply(307)
            return
        try:
            try:
                if self.server.meter.measure() + APK_BYTES > TRAFFIC_LIMIT:
                    self.reply(307)
                    return
                apk = APK_PATH.open('rb')
            except (OSError, ValueError, KeyError, TypeError):
                self.reply(307)
                return
            with apk:
                if os.fstat(apk.fileno()).st_size != APK_BYTES:
                    self.reply(307)
                    return
                self.connection.settimeout(30)
                self.reply(200, APK_BYTES)
                try:
                    shutil.copyfileobj(apk, self.wfile, length=64 * 1024)
                except (BrokenPipeError, ConnectionResetError, TimeoutError):
                    pass
        finally:
            self.server.slot.release()

    def do_GET(self):
        self.download(body=True)

    def do_HEAD(self):
        self.download(body=False)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('interface')
    parser.add_argument('--initialize-traffic', type=int)
    args = parser.parse_args()
    meter = TrafficMeter(STATE_PATH, args.interface)
    if args.initialize_traffic is not None:
        meter.measure(initial_bytes=args.initialize_traffic)
    else:
        server = ThreadingHTTPServer(('127.0.0.1', 18747), DownloadHandler)
        server.slot = threading.Lock()
        server.meter = meter
        threading.Thread(target=meter.poll, daemon=True).start()
        server.serve_forever()
