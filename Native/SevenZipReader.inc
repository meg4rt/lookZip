// Read-only commands for the same isolated helper as the writer.
// The host owns destination paths. Extraction returns only selected bytes.
namespace {
enum ReadStatus { NeedPassword = 16, MissingVolume, Unsupported, PasswordOrDamaged, FileLimit };
constexpr UInt32 maxReadItems = 100000;
constexpr UInt32 maxVolumes = 256;

template<class T> void emit(T value) {
    if (fwrite(&value, sizeof(value), 1, stdout) != 1) throw OutputError;
}

std::string utf8(const wchar_t *value) {
    AString result;
    ConvertUnicodeToUTF8(UString(value), result);
    return std::string(result.Ptr(), result.Len());
}

bool leaf(const std::string &name) {
    return !name.empty() && name != "." && name != ".." &&
        name.find_first_of("/\\") == std::string::npos;
}

// Match only the suffix of Swift-validated ZIP and RAR volume names. Preserve
// the exact stem and number, and always open the original directory entry.
std::string volumeKey(std::string name, UInt32 format) {
    if (format == 1) {
        const auto dot = name.rfind('.');
        if (dot != std::string::npos)
            for (size_t i = dot + 1; i < name.size(); ++i)
                if (name[i] >= 'A' && name[i] <= 'Z') name[i] += 'a' - 'A';
    }
    if ((format == 3 || format == 0xcc) && name.size() > 4) {
        const auto i = name.size() - 4;
        if (name[i] == '.' && (name[i+1] == 'r' || name[i+1] == 'R') &&
            (name[i+2] == 'a' || name[i+2] == 'A') && (name[i+3] == 'r' || name[i+3] == 'R'))
            name.replace(i, 4, ".rar");
    }
    return name;
}

struct ReadRequest {
    UInt32 format;
    std::string path;
    UString password;
    std::unordered_map<std::string, std::string> volumes;
    std::vector<UInt32> indices;
    bool all;

    ~ReadRequest() { password.Wipe_and_Empty(); }
    ReadRequest(bool extract) {
        if (number<UInt32>() != 0x31525a4c) throw BadRequest; // LZR1
        format = number<UInt32>(); // 1 ZIP, 3 RAR, 7 7z, CC RAR5, EA split 7z, EB byte-split ZIP
        if (format != 1 && format != 3 && format != 7 && format != 0xcc && format != 0xea && format != 0xeb)
            throw BadRequest;
        path = text(65535);
        if (path.empty() || path[0] != '/') throw BadRequest;
        password = unicode(text(511));
        const auto count = number<UInt32>();
        if (count > maxVolumes) throw ResourceLimit;
        for (UInt32 i = 0; i < count; ++i) {
            auto name = text(1023);
            if (!leaf(name)) throw BadRequest;
            auto key = volumeKey(name, format);
            if (!volumes.emplace(std::move(key), std::move(name)).second) throw BadRequest;
        }
        const auto wanted = number<UInt32>();
        all = wanted == UINT32_MAX;
        if ((!extract && wanted) || (extract && !wanted) ||
            (all && format != 1) || (!all && wanted > maxReadItems)) throw BadRequest;
        if (!all)
            for (UInt32 i = 0; i < wanted; ++i) {
                auto ordinal = number<UInt32>();
                if (!indices.empty() && ordinal <= indices.back()) throw BadRequest;
                indices.push_back(ordinal);
            }
    }
};

CMyComPtr<IInArchive> handler(UInt32 kind) {
    auto id = format7z;
    id.Data4[5] = Byte(kind);
    CMyComPtr<IInArchive> h;
    if (CreateObject(&id, &IID_IInArchive, (void **)&h) != S_OK) throw Unsupported;
    return h;
}

CMyComPtr<IInStream> inputAt(int dir, const char *name, bool follow) {
    Descriptor fd(openat(dir, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (follow ? 0 : O_NOFOLLOW)));
    if (fd.fd < 0 && (errno == EMFILE || errno == ENFILE)) throw FileLimit;
    struct stat info;
    if (fd.fd < 0 || fstat(fd.fd, &info) != 0 || !S_ISREG(info.st_mode)) return {};
    return CMyComPtr<IInStream>(new Input(std::move(fd), nullptr));
}

class ReadOpen final : public IArchiveOpenCallback, public IArchiveOpenVolumeCallback,
                       public ICryptoGetTextPassword, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_3(IArchiveOpenCallback, IArchiveOpenVolumeCallback, ICryptoGetTextPassword)
public:
    const ReadRequest &request;
    int dir;
    UString name;
    bool passwordRequested = false, fileLimit = false;
    ReadOpen(const ReadRequest &r, int directory, const std::string &base)
        : request(r), dir(directory), name(unicode(base)) {}
};
Z7_COM7F_IMF(ReadOpen::SetTotal(const UInt64 *, const UInt64 *)) { return S_OK; }
Z7_COM7F_IMF(ReadOpen::SetCompleted(const UInt64 *, const UInt64 *)) { return S_OK; }
Z7_COM7F_IMF(ReadOpen::CryptoGetTextPassword(BSTR *value)) {
    passwordRequested = true;
    *value = nullptr;
    return request.password.IsEmpty() ? E_ABORT : StringToBstr(request.password, value);
}
Z7_COM7F_IMF(ReadOpen::GetProperty(PROPID key, PROPVARIANT *value)) {
    try {
        CPropVariant prop;
        if (key == kpidName) prop = name;
        prop.Detach(value);
        return S_OK;
    } catch (...) { return E_OUTOFMEMORY; }
}
Z7_COM7F_IMF(ReadOpen::GetStream(const wchar_t *value, IInStream **stream)) {
    *stream = nullptr;
    try {
        const auto candidate = utf8(value);
        // An archive can request only names already validated by the Swift snapshot.
        const auto found = request.volumes.find(volumeKey(candidate, request.format));
        if (found == request.volumes.end()) return S_FALSE;
        auto file = inputAt(dir, found->second.c_str(), false);
        if (!file) return S_FALSE;
        *stream = file.Detach();
        return S_OK;
    } catch (ReadStatus status) {
        fileLimit = status == FileLimit;
        return E_FAIL;
    } catch (...) { return E_OUTOFMEMORY; }
}

CPropVariant itemProperty(IInArchive &archive, UInt32 index, PROPID key) {
    CPropVariant value;
    if (archive.GetProperty(index, key, &value) != S_OK) throw VerificationError;
    return value;
}

CPropVariant archiveProperty(IInArchive &archive, PROPID key) {
    CPropVariant value;
    if (archive.GetArchiveProperty(key, &value) != S_OK) throw VerificationError;
    return value;
}

bool flag(IInArchive &archive, UInt32 index, PROPID key) {
    auto value = itemProperty(archive, index, key);
    return value.vt == VT_BOOL && value.boolVal != 0;
}

bool link(IInArchive &archive, UInt32 index, PROPID key) {
    auto value = itemProperty(archive, index, key);
    return value.vt == VT_BSTR && value.bstrVal && value.bstrVal[0];
}

bool special(IInArchive &archive, UInt32 index) {
    if (flag(archive, index, kpidIsAltStream) || flag(archive, index, kpidIsAnti) ||
        link(archive, index, kpidSymLink) || link(archive, index, kpidHardLink) ||
        link(archive, index, kpidCopyLink)) return true;
    auto posix = itemProperty(archive, index, kpidPosixAttrib);
    auto attr = itemProperty(archive, index, kpidAttrib);
    if (attr.vt == VT_UI4 && (attr.ulVal & 0x400)) return true; // Reparse point.
    const auto mode = posix.vt == VT_UI4 ? posix.ulVal : attr.vt == VT_UI4 ? attr.ulVal >> 16 : 0;
    const auto type = mode & S_IFMT;
    return type && type != S_IFREG && type != S_IFDIR;
}

void openChecked(IInArchive &archive, IInStream *stream, ReadOpen *callback) {
    const UInt64 start = 0;
    auto result = archive.Open(stream, &start, callback);
    if (callback->fileLimit) throw FileLimit;
    CPropVariant flags, error;
    archive.GetArchiveProperty(kpidErrorFlags, &flags);
    archive.GetArchiveProperty(kpidError, &error);
    if (error.vt == VT_BSTR && error.bstrVal &&
        std::wstring_view(error.bstrVal).find(L"Missing volume : ") == 0) throw MissingVolume;
    UInt32 mask = flags.vt == VT_UI4 ? flags.ulVal : 0;
    if ((mask & kpv_ErrorFlags_EncryptedHeadersError) ||
        (result != S_OK && callback->passwordRequested)) throw NeedPassword;
    if (mask & (kpv_ErrorFlags_UnsupportedMethod | kpv_ErrorFlags_UnsupportedFeature)) throw Unsupported;
    if (result != S_OK || mask) throw VerificationError;
}

void listItems(IInArchive &archive, UInt32 count) {
    emit(UInt32(0x324c5a4c)); // LZL2
    emit(count);
    size_t budget = 64u << 20;
    for (UInt32 i = 0; i < count; ++i) {
        auto path = itemProperty(archive, i, kpidPath);
        if (path.vt != VT_BSTR || !path.bstrVal) throw VerificationError;
        auto name = utf8(path.bstrVal);
        if (name.empty() || name.size() > 65535 || budget < name.size() + 33) throw ResourceLimit;
        budget -= name.size() + 33;
        auto size = itemProperty(archive, i, kpidSize);
        auto packed = itemProperty(archive, i, kpidPackSize);
        auto date = itemProperty(archive, i, kpidMTime);
        auto crc = itemProperty(archive, i, kpidCRC);
        uint8_t type = special(archive, i) ? 2 : flag(archive, i, kpidIsDir) ? 1 : 0;
        if (type == 0 && size.vt != VT_UI8) throw VerificationError;
        const bool encrypted = flag(archive, i, kpidEncrypted);
        emit(UInt32(name.size()));
        emit(uint8_t(type | (encrypted ? 4 : 0) | (crc.vt == VT_UI4 ? 8 : 0)));
        emit(size.vt == VT_UI8 ? size.uhVal.QuadPart : UInt64(0));
        emit(packed.vt == VT_UI8 ? packed.uhVal.QuadPart : UINT64_MAX);
        emit(date.vt == VT_FILETIME ? (UInt64(date.filetime.dwHighDateTime) << 32) | date.filetime.dwLowDateTime : UInt64(0));
        emit(crc.vt == VT_UI4 ? crc.ulVal : UInt32(0));
        if (fwrite(name.data(), name.size(), 1, stdout) != 1) throw OutputError;
    }
}

class ReadSink final : public ISequentialOutStream, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_1(ISequentialOutStream)
};
Z7_COM7F_IMF(ReadSink::Write(const void *data, UInt32 size, UInt32 *processed)) {
    const auto n = fwrite(data, 1, size, stdout);
    if (processed) *processed = UInt32(n);
    return n == size ? S_OK : E_FAIL;
}

class ReadExtract final : public IArchiveExtractCallback, public ICryptoGetTextPassword, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_2(IArchiveExtractCallback, ICryptoGetTextPassword)
    Z7_IFACE_COM7_IMP(IProgress)
public:
    IInArchive &archive;
    const ReadRequest &request;
    UInt32 total, done = 0;
    int status = VerificationError;
    bool extracting = false, encryptedItem = false;
    ReadExtract(IInArchive &a, const ReadRequest &r, UInt32 count) : archive(a), request(r), total(count) {}
};
Z7_COM7F_IMF(ReadExtract::SetTotal(UInt64)) { return S_OK; }
Z7_COM7F_IMF(ReadExtract::SetCompleted(const UInt64 *)) { return S_OK; }
Z7_COM7F_IMF(ReadExtract::GetStream(UInt32 index, ISequentialOutStream **out, Int32 mode)) {
    *out = nullptr;
    try {
        // A solid block can request a password only once, before the first
        // GetStream. Track the actual item, including skipped/tested members.
        encryptedItem = flag(archive, index, kpidEncrypted);
        extracting = mode == NArchive::NExtract::NAskMode::kExtract;
        if (!extracting) return S_OK;
        if (done >= total || index != (request.all ? done : request.indices[done])) { status = BadRequest; return E_FAIL; }
        if (flag(archive, index, kpidIsDir) || special(archive, index)) { status = Unsupported; return E_FAIL; }
        CMyComPtr<ISequentialOutStream> sink = new ReadSink();
        *out = sink.Detach();
        return S_OK;
    } catch (...) { return E_FAIL; }
}
Z7_COM7F_IMF(ReadExtract::PrepareOperation(Int32)) { return S_OK; }
Z7_COM7F_IMF(ReadExtract::SetOperationResult(Int32 result)) {
    using namespace NArchive::NExtract::NOperationResult;
    if (result != kOK) {
        if (result == kWrongPassword || status == NeedPassword) status = NeedPassword;
        else if (result == kUnsupportedMethod) status = Unsupported;
        else if (encryptedItem && (result == kDataError || result == kCRCError))
            status = request.password.IsEmpty() ? NeedPassword : PasswordOrDamaged;
        else status = VerificationError;
        return E_FAIL;
    }
    if (extracting) ++done;
    extracting = false;
    return S_OK;
}
Z7_COM7F_IMF(ReadExtract::CryptoGetTextPassword(BSTR *value)) {
    *value = nullptr;
    if (!request.password.IsEmpty()) return StringToBstr(request.password, value);
    status = NeedPassword;
    return E_ABORT;
}

int readArchive(bool extract) {
    ReadRequest r(extract);
    // Format7zF initializes its conversion policy from the C startup locale.
    // Our single-request helper receives UTF-8, including libarchive ZIP passwords.
    if (r.format == 1 || r.format == 0xeb) g_ForceToUTF8 = true;
    const std::string full = r.path;
    auto slash = full.rfind('/');
    if (slash == std::string::npos || full[0] != '/') throw BadRequest;
    const auto base = full.substr(slash + 1);
    // The user-selected input may be a link for single archives. Side volumes never are.
    Descriptor dir(open(full.substr(0, slash ? slash : 1).c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC));
    if (dir.fd < 0 && (errno == EMFILE || errno == ENFILE)) throw FileLimit;
    if (dir.fd < 0) throw Changed;
    auto source = inputAt(dir.fd, base.c_str(), r.volumes.empty());

    if (!source) throw Changed;
    auto *opener = new ReadOpen(r, dir.fd, base);
    CMyComPtr<IArchiveOpenCallback> callback = opener;
    CMyComPtr<IInArchive> split;
    if (r.format == 0xea || r.format == 0xeb) {
        split = handler(0xea);
        openChecked(*split, source, opener);
        const auto found = archiveProperty(*split, kpidNumVolumes);
        if (found.vt == VT_UI4 && found.ulVal != r.volumes.size()) throw MissingVolume;
        CMyComPtr<IInArchiveGetStream> joined;
        CMyComPtr<ISequentialInStream> seq;
        source.Release(); // Split retains the original stream. QueryInterface needs an empty target.
        if (split.QueryInterface(IID_IInArchiveGetStream, &joined) != S_OK ||
            joined->GetStream(0, &seq) != S_OK ||
            seq.QueryInterface(IID_IInStream, &source) != S_OK) throw VerificationError;
        r.format = r.format == 0xea ? 7 : 1;
    }
    const bool diskZip = r.format == 1 && !split && !r.volumes.empty();
    auto archive = handler(r.format);

    openChecked(*archive, source, opener);
    if (diskZip || r.format == 3 || r.format == 0xcc) {
        const auto volumeCount = archiveProperty(*archive, kpidNumVolumes);
        if (diskZip && volumeCount.vt != VT_UI4) throw VerificationError;
        if (volumeCount.vt == VT_UI4 && (diskZip || volumeCount.ulVal > 1) && volumeCount.ulVal != r.volumes.size())
            throw MissingVolume;
    }
    UInt32 count = 0;

    if (archive->GetNumberOfItems(&count) != S_OK) throw VerificationError;
    if (count > maxReadItems) throw ResourceLimit;
    if (extract) {
        if (!r.all && (r.indices.empty() || r.indices.back() >= count)) throw VerificationError;
        const auto n = r.all ? count : UInt32(r.indices.size());
        auto *decoder = new ReadExtract(*archive, r, n);
        CMyComPtr<IArchiveExtractCallback> output = decoder;
        auto result = archive->Extract(r.all ? nullptr : r.indices.data(), r.all ? UINT32_MAX : n, 0, output);
        if (result != S_OK || decoder->done != n) {
            return decoder->status;
        }
    } else listItems(*archive, count);
    if (archive->Close() != S_OK || fflush(stdout) != 0) throw VerificationError;
    return 0;
}
} // namespace
