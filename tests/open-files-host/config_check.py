from pathlib import Path
import json, plistlib, xml.etree.ElementTree as ET

root=Path(__file__).resolve().parents[2]
attr='{http://schemas.android.com/apk/res/android}'
manifest=ET.parse(root/'cross-platform/app/android/app/src/main/AndroidManifest.xml')
activity=next(x for x in manifest.findall('./application/activity') if x.get(attr+'name')=='cc.huevia.sharedapp.MainActivity')
filters=activity.findall('intent-filter')
def accepts(action,mime):
    return any(any(a.get(attr+'name')=='android.intent.action.'+action for a in f.findall('action')) and any(d.get(attr+'mimeType')==mime for d in f.findall('data')) for f in filters)
checks=[]
def check(name,value):
    assert value,name
    checks.append(name)
check('external opens reuse the current editor/backend',activity.get(attr+'launchMode')=='singleTask')
for action in ['VIEW','SEND','SEND_MULTIPLE']:
    for mime in ['image/jpeg','image/png','image/x-nikon-nef','application/octet-stream']:
        check(action+' '+mime,accepts(action,mime))
for ext in ['ncp','np2','np3','nef','jpg']:
    check('extension '+ext,any(ext in d.get(attr+'pathPattern','') for f in filters for d in f.findall('data')))
check('USB attach retained', any(a.get(attr+'name')=='android.hardware.usb.action.USB_DEVICE_ATTACHED' for f in filters for a in f.findall('action')))
check('document URIs bypass Flutter routes',any(m.get(attr+'name')=='flutter_deeplinking_enabled' and m.get(attr+'value')=='false' for m in activity.findall('meta-data')))
plist=plistlib.loads((root/'cross-platform/app/ios/Runner/Info.plist').read_bytes())
types={t for row in plist['CFBundleDocumentTypes'] for t in row['LSItemContentTypes']}
for value in ['cc.huevia.ncp','cc.huevia.np2','cc.huevia.np3','public.jpeg','public.png','public.camera-raw-image']:
    check('iOS document '+value,value in types)
declared={row['UTTypeIdentifier'] for row in plist['UTImportedTypeDeclarations']}
check('custom types declared', {'cc.huevia.ncp','cc.huevia.np2','cc.huevia.np3'}<=declared)
check('iOS retains originals',plist['LSSupportsOpeningDocumentsInPlace'] is False)
check('iOS file URLs bypass Flutter routes',plist['FlutterDeepLinkingEnabled'] is False)
check('QQ URL retained','tencent1105984855' in plist['CFBundleURLTypes'][0]['CFBundleURLSchemes'])
stage=root/'.tooling/open-files-317';stage.mkdir(exist_ok=True)
(stage/'registration-proof.json').write_text(json.dumps({'checks':checks,'passed':len(checks),'deviceResolverTested':False,'iosCompiled':False},ensure_ascii=False,indent=2),encoding='utf-8')
print('PASS file-open platform declarations:',len(checks),'checks (configuration only)')
