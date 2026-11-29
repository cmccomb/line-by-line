"""Render offline playback assets in a single headless Chrome session."""

import base64
import fcntl
import json
import os
import select
import subprocess
import time


class FrameCapture:
    def __init__(self, chrome, profile):
        self.chrome = chrome
        self.profile = profile
        self.message_id = 0
        self.pending = b''
        self.session = None

    def __enter__(self):
        with self.profile.joinpath('chrome.log').open('wb') as log:
            read_command, self.command = os.pipe()
            self.response, write_response = os.pipe()
            # Chrome reads protocol messages on descriptor 3 and writes them on 4.
            command_fd = fcntl.fcntl(read_command, fcntl.F_DUPFD, 10)
            response_fd = fcntl.fcntl(write_response, fcntl.F_DUPFD, 10)
            try:
                self.process = subprocess.Popen([
                    '/bin/bash', '-c', 'exec 3<&"$1" 4>&"$2"; shift 2; exec "$@"',
                    'chrome-pipe', str(command_fd), str(response_fd), str(self.chrome),
                    '--headless', '--remote-debugging-pipe', '--hide-scrollbars',
                    '--force-device-scale-factor=1', '--no-first-run', '--no-default-browser-check',
                    '--disable-background-networking', '--disable-component-update', '--disable-sync',
                    '--disable-extensions', '--disable-breakpad', '--disable-quic', '--no-proxy-server',
                    '--host-resolver-rules=MAP * ~NOTFOUND', f'--user-data-dir={self.profile}',
                ], pass_fds=(command_fd, response_fd), stdout=log, stderr=log)
            except OSError:
                os.close(self.command)
                os.close(self.response)
                raise
            finally:
                for descriptor in (read_command, write_response, command_fd, response_fd):
                    os.close(descriptor)
        return self

    def __exit__(self, *_):
        os.close(self.command)
        os.close(self.response)
        try:
            self.process.wait(timeout=4)
        except subprocess.TimeoutExpired:
            self.process.kill()
            self.process.wait()

    def request(self, method, **params):
        self.message_id += 1
        request = {'id': self.message_id, 'method': method, 'params': params}
        if self.session:
            request['sessionId'] = self.session
        os.write(self.command, json.dumps(request).encode() + b'\0')
        deadline = time.monotonic() + 30
        while True:
            if b'\0' not in self.pending:
                if not select.select([self.response], [], [], max(0, deadline - time.monotonic()))[0]:
                    raise ValueError(f'Chrome timed out during {method}.')
                data = os.read(self.response, 256 * 1024)
                if not data:
                    raise ValueError(f'Chrome exited during {method}.')
                self.pending += data
                continue
            raw, self.pending = self.pending.split(b'\0', 1)
            message = json.loads(raw)
            if message.get('id') != self.message_id:
                continue
            if 'error' in message:
                raise ValueError(f'Chrome {method}: {message["error"]["message"]}')
            return message['result']

    def open(self, url, width=2400, height=1350):
        target = self.request('Target.createTarget', url='about:blank')['targetId']
        self.session = self.request('Target.attachToTarget', targetId=target, flatten=True)['sessionId']
        self.request('Emulation.setDeviceMetricsOverride', width=width, height=height,
                     deviceScaleFactor=1, mobile=False)
        navigation = self.request('Page.navigate', url=url)
        if navigation.get('errorText'):
            raise ValueError(navigation['errorText'])
        deadline = time.monotonic() + 10
        while True:
            count = self.evaluate('globalThis.figureFrames ?? 0')
            if count:
                self.evaluate('document.fonts.ready.then(() => true)')
                return count
            if time.monotonic() >= deadline:
                raise ValueError('The capture page could not start.')
            time.sleep(.05)

    def evaluate(self, expression):
        result = self.request('Runtime.evaluate', expression=expression, awaitPromise=True, returnByValue=True)
        if 'exceptionDetails' in result:
            raise ValueError(result['result'].get('description', 'The capture script failed.'))
        return result['result'].get('value')

    def write(self, file):
        # Advancing through two paint ticks keeps the screenshot tied to the requested state.
        self.evaluate('new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve(true))))')
        result = self.request('Page.captureScreenshot', format='png')
        file.write_bytes(base64.b64decode(result['data']))
