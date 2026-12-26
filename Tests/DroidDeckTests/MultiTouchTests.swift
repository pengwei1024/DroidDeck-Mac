import Foundation

/// Fake adb and a loopback scrcpy control socket. Never calls the installed adb.
@main
struct MultiTouchTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func file(_ name: String) -> URL { root.appendingPathComponent(name) }
        func read(_ name: String = "events") -> String { (try? String(contentsOf: file(name))) ?? "" }
        func setup(_ mode: String) throws {
            try mode.write(to: file("mode"), atomically: true, encoding: .utf8)
            for name in ["events", "frames"] { try Data().write(to: file(name)) }
        }
        func wait(_ event: String) async throws {
            for _ in 0..<150 {
                if read().contains(event) { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw Failure("Fixture timeout waiting for \(event). Observed \(read())")
        }

        try Data().write(to: file("scrcpy-server"))
        let adb = file("adb")
        try #"""
        #!/usr/bin/python3 -I
        import json, os, re, signal, socket, struct, sys, time
        from pathlib import Path
        os.chdir(Path(__file__).parent)
        _, flag, serial, op, arg, value = sys.argv
        assert flag == '-s'
        mode = Path('mode').read_text()
        def log(s):
            with open('events','a') as f: f.write(s + ' ')
        if op == 'shell' and arg == '-T' and '/dev/uinput' in value:
            if mode.startswith('native'): print('ready')
            sys.exit()
        if op == 'shell' and arg == '-T' and value == 'uinput -':
            assert serial=='ABC'
            def command(name):
                c=json.loads(sys.stdin.readline())
                assert c['command']==name and c['id']==1
                return c
            def reply(token):
                assert command('sync')['syncToken']==token
                print(json.dumps({'reason':'sync','id':1,'syncToken':token}),flush=True)
            registration=command('register')
            assert registration['name']=='DroidDeck Touch'
            assert all(list(item)==['type','data'] for item in registration['configuration'])
            maximum={a['code']:a['info']['maximum'] for a in registration['abs_info']}
            assert maximum[47]==9 and maximum[53]==1079 and maximum[54]==2399
            assert command('delay')['duration'] >= 300
            reply('ready')
            command('updateTimeBase')
            down=command('inject')['events']
            assert down[:3]==[1,330,1] and down[-3:]==[0,0,0]
            assert len(down)==3*18+6
            for i,(x,y) in enumerate([(100,100),(10,90),(90,500)]):
                assert down[3+18*i:15+18*i]==[3,47,i,3,57,i+1,3,53,x,3,54,y]
            log('down')
            begin=time.monotonic()
            if mode=='nativeCancel':
                # Deliver the outstanding DOWN together with the release ack.
                assert command('sync')['syncToken']=='down'
            else: reply('down')
            command('updateTimeBase')
            assert command('inject')['events']==[1,330,0,3,47,0,3,57,-1,3,47,1,3,57,-1,3,47,2,3,57,-1,0,0,0]
            assert command('delay')['duration']>0
            if mode=='native': assert time.monotonic()-begin>=0.19
            log('up')
            if mode=='nativeCancel':
                print(json.dumps({'reason':'sync','id':1,'syncToken':'down'}),end='')
            if mode != 'nativeLost': reply('released')
            sys.exit()
        if op == 'push':
            assert Path(arg).resolve() == Path('scrcpy-server').resolve()
            assert re.fullmatch('/data/local/tmp/droiddeck-[0-9A-F-]+[.]jar', value)
            Path('jar').write_text(value)
            Path('serial').write_text(serial)
            log('push')
            sys.exit()
        assert Path('serial').read_text() == serial
        jar = Path('jar').read_text()
        if op == 'forward' and arg == 'tcp:0':
            assert re.fullmatch('localabstract:scrcpy_[0-7][0-9a-f]{7}', value)
            Path('scid').write_text(value[-8:])
            with socket.socket() as s:
                s.bind(('127.0.0.1',0))
                port = str(s.getsockname()[1])
                Path('port').write_text(port)
                log('forward')
                if mode == 'slow': time.sleep(.25)
                print(port)
            sys.exit()
        port = Path('port').read_text()
        if op == 'forward':
            assert arg == '--remove' and value == 'tcp:' + port
            log('unforward')
            sys.exit()
        assert op == 'shell'
        if arg == '-T':
            assert value == "rm -f '" + jar + "'"
            log('remove')
            sys.exit()
        assert arg == '-tt'
        assert value.startswith('chmod 0444 '+jar+' && CLASSPATH='+jar+' exec app_process / com.genymobile.scrcpy.Server 5.1 ')
        assert 'scid=' + Path('scid').read_text() in value.split()
        required = 'tunnel_forward=true video=false audio=false control=true send_device_meta=false send_dummy_byte=true clipboard_autosync=false power_on=false cleanup=false log_level=debug'
        assert set(required.split()) <= set(value.split())
        signal.signal(signal.SIGTERM, lambda *args: (log('terminated'),sys.exit()))
        log('launch')
        if mode == 'hang': time.sleep(10)
        s = socket.socket()
        s.settimeout(4)
        s.bind(('127.0.0.1',int(port)))
        s.listen()
        s.accept()[0].close() # forward is up but the first probe fails
        conn, _ = s.accept()
        conn.sendall(b'\0')
        conn.settimeout(4)
        r = conn.makefile('rb')
        active, moving, released = [], [], []
        down = True
        while True:
            data = r.read(32)
            if not data: break
            kind, action, pointer, x, y, w, h, pressure, ab, buttons = struct.unpack('>BBQiiHHHII',data)
            assert (kind,w,h,ab,buttons) == (2,1080,2400,0,0)
            assert pressure == (0 if action == 1 else 65535)
            if action == 0:
                assert down and pointer == len(active)
                active.append((x,y))
                if mode in ('hold','holdMove','holdCancel'):
                    last_down=time.monotonic()
                    if len(active)==3: log('holding')
                if mode == 'drop':
                    log('lost')
                    conn.setsockopt(socket.SOL_SOCKET,socket.SO_LINGER,struct.pack('ii',1,0))
                    sys.exit(1)
            elif action == 2:
                assert mode not in ('hold','holdCancel')
                if down:
                    if mode == 'holdMove': assert time.monotonic() - last_down >= .19
                    log('moving')
                    moving.append(active.copy())
                    down = False
                if pointer == 0: moving.append([])
                assert pointer == len(moving[-1])
                moving[-1].append((x,y))
                active[pointer] = (x,y)
            else:
                if mode == 'hold' and not released: assert time.monotonic() - last_down >= .19
                assert action == 1 and pointer == len(active)-1 and active.pop() == (x,y)
                released.append(pointer)
        assert not active and 2 <= len(released) <= 10 and all(len(frame)==len(released) for frame in moving)
        Path('frames').write_text('\n'.join(' '.join('%d,%d'%p for p in frame) for frame in moving))
        time.sleep(.08) # terminating the subprocess immediately after UP would lose this marker
        log('drained')
        if mode == 'denied': print('[server] ERROR: Could not invoke method')
        if mode == 'unconfirmed': sys.exit()
        print('[server] DEBUG: Controller stopped')
        """#.write(to: adb, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let tools = Tools(adb: adb, scrcpy: root, assets: root)
        let a = Client(tools: tools, serial: "ABC"), b = Client(tools: tools, serial: "XYZ")
        let touch = MultiTouch()
        defer { touch.stop() }
        let p = TouchPoint.init(x:y:)
        let paths = [[p(100,100), p(400,190), p(700,40)],
                     [p(10,90), p(90,410), p(90,220), p(310,310)],
                     [p(90,500), p(90,800)]]
        let finished = "push forward launch moving drained unforward remove "
        do { try await touch.swipe(a, paths: paths, durationMs: 180, width: 65536, height: 2400); fatalError() }
        catch is Failure { precondition(read().isEmpty) }
        try setup("normal")
        try await touch.swipe(a, paths: paths, durationMs: 180, width: 1080, height: 2400)
        precondition(read() == finished && !touch.isRunning, read())
        let frames = read("frames").split(separator: "\n")
        precondition(frames.first == "100,100 10,90 90,500" && frames.last == "700,40 310,310 90,800")
        precondition(frames.contains("300,160 90,410 90,600"))
        precondition(frames.contains("400,190 90,315 90,650"))
        precondition(frames.contains("500,140 90,220 90,700"))
        precondition((20...25).contains(frames.count))
        print("OK  scrcpy 5.1 framing, independent path timing, reverse UPs, normal controller exit")

        try setup("dense")
        let dense = (0..<10).map { x in (0..<32).map { y in p(x, y) } }
        try await touch.swipe(b, paths: dense, durationMs: 10, width: 1080, height: 2400)
        precondition(read() == finished && read("serial") == "XYZ")
        precondition(read("frames").split(separator: "\n").count == 32)
        print("OK  ten fingers, every vertex preserved, new target on device switch")

        let starts = paths.map { $0[0] }
        func hold(_ ms: Int = 200) async throws -> String {
            try await touch.longPress(a, points:starts, durationMs:ms, width:1080, height:2400, rotation:0)
        }
        try setup("native")
        let backend = try await hold()
        precondition(backend == "uinput" && read() == "down up ")
        try setup("nativeLost")
        do { _ = try await hold(); fatalError("lost acknowledgement") } catch {}
        precondition(read() == "down up ", "Do not replay failed presses")
        try setup("hold")
        let fallback = try await hold()
        let held = "push forward launch holding drained unforward remove "
        precondition(fallback == "scrcpy" && read() == held && read("frames").isEmpty)
        try setup("holdMove")
        try await touch.swipe(a, paths:paths, durationMs:150, width:1080, height:2400, holdMs:200)
        precondition(read() == held.replacingOccurrences(of:"holding",with:"holding moving"))
        for (mode,event) in [("nativeCancel","down"),("holdCancel","holding")] {
            try setup(mode)
            let task = Task { try await hold(4500) }
            try await wait(event)
            touch.stop()
            do { _ = try await task.value; fatalError("ignored cancellation") } catch is CancellationError {}
            precondition(!touch.isRunning && read() == (mode == "nativeCancel" ? "down up " : held),read())
        }
        print("OK  uinput three-finger hold, scrcpy fallback, delayed movement, cancellation and no replay")

        for (mode, event) in [("cancel", "moving"), ("slow", "forward"), ("hang", "launch")] {
            try setup(mode)
            let pending = Task { try await touch.swipe(a, paths: paths, durationMs: 4000, width: 1080, height: 2400) }
            try await wait(event)
            precondition(touch.isRunning)
            do { try await touch.swipe(b, paths: paths, durationMs: 100, width: 1080, height: 2400); fatalError() }
            catch { precondition(error.localizedDescription.contains("进行中")) }
            if mode == "slow" { pending.cancel() } else { touch.stop() }
            do { try await pending.value; fatalError("Ignored cancellation") } catch is CancellationError {}
            precondition(!touch.isRunning && read().hasSuffix("unforward remove "), read())
            if mode == "cancel" { precondition(read() == finished && !read("frames").contains("700,40")) }
            if mode == "slow" { precondition(!read().contains("launch")) }
            if mode == "hang" { precondition(read().contains("terminated")) }
        }
        print("OK  cancellation during forwarding, startup and gesture, all contacts released")

        for mode in ["drop", "denied", "unconfirmed"] {
            try setup(mode)
            do { try await touch.swipe(a, paths: paths, durationMs: 100, width: 1080, height: 2400); fatalError("Expected failure") }
            catch is Failure {}
            precondition(read() == (mode == "drop" ? "push forward launch lost unforward remove " : finished), read())
        }
        print("PASS  disconnected and rejected input reported without replay")
    }
}
