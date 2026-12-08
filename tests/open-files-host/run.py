"""Host doubles test receiver routing; device resolver/URI grants need a phone."""
from pathlib import Path
import os, subprocess, sys

root=Path(__file__).resolve().parents[2]
stage=Path(os.environ.get('HUEVIA_OPEN_FILES_TEST_OUT',str(root/'.tooling/open-files-host')))
classes=stage/'host-classes';classes.mkdir(parents=True,exist_ok=True)
core=root/'cross-platform/.build/core-jvm/classes'
flutter=root/'.tooling/cross-platform187/flutter-sdk/bin/cache/artifacts/engine/android-arm64-release/flutter.jar'
if not (core/'cc/huevia/shared/ImportBoundaryTest.class').exists():
    subprocess.run([sys.executable,str(root/'cross-platform/tool/core_check.py')],cwd=root,check=True)
java=Path(os.environ.get('JAVA_HOME','D:/dev/Java/jdk-17.0.19'))/'bin'
javac=java/('javac.exe' if os.name=='nt' else 'javac')
java_executable=java/('java.exe' if os.name=='nt' else 'java')
sources=list((Path(__file__).parent/'stubs').rglob('*.java'))+[
    root/'tests/album-stubs/android/os/Handler.java',
    Path(__file__).parent/'NativeOpenFilesHostTest.java',
    root/'cross-platform/app/android/app/src/main/java/cc/huevia/sharedapp/NativeOpenFiles.java',
    root/'cross-platform/core/java/cc/huevia/shared/SharedImport.java',
    root/'cross-platform/core/test/cc/huevia/shared/ImportBoundaryTest.java',
]
args=['--release','11','-encoding','UTF-8','-cp',str(core)+os.pathsep+str(flutter),'-d',str(classes)]+list(map(str,sources))
argfile=stage/'host.args';argfile.write_text('\n'.join('"'+x.replace('\\','/')+'"' for x in args),encoding='utf-8')
with (stage/'host-compile.log').open('wb') as out:
    subprocess.run([str(javac),'-J-Duser.language=en','-J-Dfile.encoding=UTF-8','@'+str(argfile)],cwd=root,stdout=out,stderr=subprocess.STDOUT,check=True)
data=stage/('host-data-'+str(os.getpid()))
with (stage/'host-run.log').open('wb') as out:
    subprocess.run([str(java_executable),'-Dfile.encoding=UTF-8','-cp',str(classes)+os.pathsep+str(core)+os.pathsep+str(flutter),'cc.huevia.sharedapp.NativeOpenFilesHostTest',str(data)],cwd=root,stdout=out,stderr=subprocess.STDOUT,check=True)
print((stage/'host-run.log').read_text(encoding='utf-8'))
