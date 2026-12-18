#!/usr/bin/env python3
from pathlib import Path
import plistlib

def save(name,data):Path(name).write_bytes(plistlib.dumps(data))
types=['public.zip-archive','com.pkware.zip-archive','public.tar-archive','org.gnu.gnu-tar-archive','org.gnu.gnu-zip-tar-archive','public.tar-bzip2-archive','org.gnu.gnu-zip-archive','public.bzip2-archive','org.tukaani.xz-archive','org.tukaani.tar-xz-archive','org.7-zip.7-zip-archive','com.rarlab.rar-archive','com.rarlab.rar','public.rar-archive']
base=dict(CFBundleDevelopmentRegion='en',CFBundleLocalizations=['en','zh-Hans'],CFBundleInfoDictionaryVersion='6.0',CFBundleShortVersionString='1.0.17',CFBundleVersion='25',LSMinimumSystemVersion='13.0')
imports=[dict(UTTypeIdentifier=uti,UTTypeDescription=ext.upper()+' Archive',UTTypeConformsTo=['public.archive','public.data'],UTTypeTagSpecification={'public.filename-extension':[ext]}) for uti,ext in [('com.rarlab.rar-archive','rar'),('org.7-zip.7-zip-archive','7z')]]
save('LookZip/Info.plist',dict(base,CFBundleIdentifier='app.lookzip.mac',CFBundleExecutable='LookZip',CFBundleName='LookZip',CFBundlePackageType='APPL',CFBundleIconFile='AppIcon',NSPrincipalClass='NSApplication',NSHighResolutionCapable=True,LSApplicationCategoryType='public.app-category.utilities',LookZipNative7Zip=True,UTImportedTypeDeclarations=imports,CFBundleDocumentTypes=[dict(CFBundleTypeName='Archive',CFBundleTypeRole='Viewer',LSHandlerRank='Alternate',LSItemContentTypes=types)]))
save('LookZipPreview/Info.plist',dict(base,CFBundleIdentifier='app.lookzip.mac.preview',CFBundleExecutable='LookZipPreview',CFBundleName='LookZipPreview',CFBundleDisplayName='LookZip Preview',CFBundlePackageType='XPC!',NSExtension=dict(NSExtensionPointIdentifier='com.apple.quicklook.preview',NSExtensionPrincipalClass='PreviewViewController',NSExtensionAttributes=dict(QLSupportedContentTypes=types,QLIsDataBasedPreview=False))))
save('LookZipPreview/LookZipPreview.entitlements',{'com.apple.security.app-sandbox':True,'com.apple.security.files.user-selected.read-only':True})
