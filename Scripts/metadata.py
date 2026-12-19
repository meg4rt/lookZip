#!/usr/bin/env python3
from pathlib import Path
import plistlib

def save(name,data):Path(name).write_bytes(plistlib.dumps(data))
types=['app.lookzip.zip-first-volume','public.zip-archive','com.pkware.zip-archive','public.tar-archive','org.gnu.gnu-tar-archive','org.gnu.gnu-zip-tar-archive','public.tar-bzip2-archive','org.gnu.gnu-zip-archive','public.bzip2-archive','org.tukaani.xz-archive','org.tukaani.tar-xz-archive','org.7-zip.7-zip-archive','com.rarlab.rar-archive','com.rarlab.rar','public.rar-archive']
base=dict(CFBundleDevelopmentRegion='en',CFBundleLocalizations=['en','zh-Hans'],CFBundleInfoDictionaryVersion='6.0',CFBundleShortVersionString='1.1.7',CFBundleVersion='37',LSMinimumSystemVersion='13.0')
imports=[dict(UTTypeIdentifier=uti,UTTypeDescription=ext.upper()+' Archive',UTTypeConformsTo=['public.archive','public.data'],UTTypeTagSpecification={'public.filename-extension':[ext]}) for uti,ext in [('app.lookzip.zip-first-volume','z01'),('com.rarlab.rar-archive','rar'),('org.7-zip.7-zip-archive','7z')]]
for uti, suffixes in [
        ('org.zstandard.zstd', ['zst']), ('app.lookzip.zstd-tar', ['tzst']),
        ('org.lz4.lz4', ['lz4']), ('org.tukaani.lzma-archive', ['lzma']),
        ('com.sun.java-archive', ['jar']), ('app.lookzip.java-web-archive', ['war']),
        ('com.android.package-archive', ['apk']), ('com.microsoft.cab-archive', ['cab']),
        ('public.cpio-archive', ['cpio']), ('com.apple.xar-archive', ['xar']),
        ('app.lookzip.lha-archive', ['lha', 'lzh'])]:
    types.append(uti)
    imports.append(dict(UTTypeIdentifier=uti,UTTypeDescription=suffixes[0].upper()+' Archive',
                        UTTypeConformsTo=['public.archive','public.data'],
                        UTTypeTagSpecification={'public.filename-extension':suffixes}))
# Finder may prefer an existing system or third-party declaration over an
# imported extension. Subscribe to those types without redefining their tags.
types += [
    'public.archive.apk', 'com.google.android.package-archive', 'com.sun.web-application-archive',
    'com.facebook.zstandard-archive', 'com.facebook.zstandard-tar-archive',
    'public.lz4-archive', 'com.microsoft.cab', 'public.archive.lha',
    'cx.c3.lha-archive', 'public.zip-archive.first-part',
]
actions = [
    ('smart','智能解压缩','Smart Extract'), ('named','解压缩到同名文件夹','Extract to Named Folder'),
    ('extract','解压缩…','Extract…'), ('compress','压缩…','Compress…'),
    ('zip','压缩为 ZIP','Compress as ZIP'), ('seven','压缩为 7z','Compress as 7z'),
    ('eachZip','分别压缩为 ZIP','Compress Separately as ZIP'),
    ('eachSeven','分别压缩为 7z','Compress Separately as 7z')]
services = [dict(NSMenuItem={'default':'LookZip '+en, 'zh-Hans':'LookZip '+zh, 'Chinese':'LookZip '+zh},
                 NSMessage='lookZip', NSPortName='LookZip', NSUserData=key,
                 NSSendTypes=['public.file-url','NSFilenamesPboardType'], NSRequiredContext={})
            for key,zh,en in actions]
save('LookZip/Info.plist',dict(base,NSServices=services,CFBundleIdentifier='app.lookzip.mac',CFBundleExecutable='LookZip',CFBundleName='LookZip',CFBundlePackageType='APPL',CFBundleIconFile='AppIcon',NSPrincipalClass='NSApplication',NSHighResolutionCapable=True,LSApplicationCategoryType='public.app-category.utilities',LookZipNative7Zip=True,UTImportedTypeDeclarations=imports,CFBundleDocumentTypes=[dict(CFBundleTypeName='Archive',CFBundleTypeRole='Viewer',LSHandlerRank='Alternate',LSItemContentTypes=types)]))
save('LookZipPreview/Info.plist',dict(base,CFBundleIdentifier='app.lookzip.mac.preview',CFBundleExecutable='LookZipPreview',CFBundleName='LookZipPreview',CFBundleDisplayName='LookZip Preview',CFBundlePackageType='XPC!',NSExtension=dict(NSExtensionPointIdentifier='com.apple.quicklook.preview',NSExtensionPrincipalClass='PreviewViewController',NSExtensionAttributes=dict(QLSupportedContentTypes=types,QLIsDataBasedPreview=False))))
save('LookZipPreview/LookZipPreview.entitlements',{'com.apple.security.app-sandbox':True,'com.apple.security.files.user-selected.read-only':True})
