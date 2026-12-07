from pathlib import Path
import subprocess,json,hashlib,base64
r=Path(r'D:/dev/ai-project/nikon-camera/.tooling/fixes234');root=Path(r'D:/dev/ai-project/nikon-camera')
adb=['D:/dev/Android/Sdk/platform-tools/adb.exe','-s','emulator-5584']
try:
    for rel in ['cross-platform/app/build/app/outputs/apk/debug/app-debug.apk','cross-platform/app/build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk']:
        p=subprocess.run(adb+['install','--no-incremental','-r','-d',str(r/rel)],capture_output=True,text=True)
        assert p.returncode==0,p.stderr
    sample=(root/'app/src/main/assets/preset-showcase/neon-street.jpg').read_bytes()
    p=subprocess.run(adb+['shell','-T',"run-as cc.huevia.next sh -c 'base64 -d > files/palette233-sample.jpg'"],input=base64.b64encode(sample)+b'\n'*4096,capture_output=True)
    assert p.returncode==0,p.stderr.decode(errors='replace')
    p=subprocess.run(adb+['exec-out','run-as','cc.huevia.next','cat','files/palette233-sample.jpg'],capture_output=True)
    assert hashlib.sha256(p.stdout).digest()==hashlib.sha256(sample).digest()
    p=subprocess.run(adb+['shell','am','instrument','-w','-e','integration','true','cc.huevia.next.test/cc.huevia.sharedapp.MediaSmokeInstrumentation'],capture_output=True,text=True,encoding='utf8',errors='replace')
    (r/'.tooling/device.log').write_text(p.stdout+p.stderr,encoding='utf8')
    ok='PASS cross-platform Flutter/native pipeline:' in p.stdout
    print(p.stdout[-4000:],flush=True)
    (r/'.tooling/device-result.json').write_text(json.dumps({'passed':ok,'adbExitCode':p.returncode}))
    out=r/'.tooling/screenshots';out.mkdir(exist_ok=True)
    for spec in ['phone-small','phone','tablet','landscape-large-text']:
        for state in ['expanded','collapsed','dragged']:
            name=spec+'-'+state+'.png'
            x=subprocess.run(adb+['exec-out','run-as','cc.huevia.next','cat','files/palette233-ui/'+name],capture_output=True)
            if x.returncode==0 and x.stdout.startswith(b'\x89PNG\r\n\x1a\n'):(out/name).write_bytes(x.stdout)
    for name in ['phone-compare-left','phone-compare-right','landscape-compare-left','landscape-compare-right','phone-np3-table','landscape-np3-table']:
        x=subprocess.run(adb+['exec-out','run-as','cc.huevia.next','cat','files/fixes234-ui/'+name+'.png'],capture_output=True)
        if x.returncode==0 and x.stdout.startswith(b'\x89PNG\r\n\x1a\n'):(out/(name+'.png')).write_bytes(x.stdout)
finally:
    restored=subprocess.run(adb+['install','--no-incremental','-r','-d',str(r/'.tooling/before-testing.apk')],capture_output=True,text=True)
    print('Restored original QA app',restored.returncode,flush=True)
    subprocess.run(adb+['shell','am','start','-n','cc.huevia.next/cc.huevia.sharedapp.MainActivity'],capture_output=True)
