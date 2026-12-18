// One process per transaction. No directory traversal or user-selected output paths.
// The host sends the manifest and passphrase over a private socket on stdin.
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cstdio>
#include <fcntl.h>
#include <string>
#include <string_view>
#include <unordered_map>
#include <sys/stat.h>
#include <unistd.h>
#include <utility>
#include <vector>

#include "Common/MyWindows.h"
#include "Common/MyCom.h"
#include "Common/UTFConvert.h"
#include "Common/StringConvert.h"
#include "Windows/PropVariant.h"
#include "7zip/Archive/IArchive.h"
#include "7zip/IPassword.h"

STDAPI CreateObject(const GUID *, const GUID *, void **);
static const GUID format7z = {0x23170F69, 0x40C1, 0x278A, {0x10,0,0,1,0x10,7,0,0}};
using NWindows::NCOM::CPropVariant;

namespace {
enum Status { BadRequest = 10, Changed, Capacity, OutputError, VerificationError, ResourceLimit };
std::atomic<int> failure{OutputError};

void readExact(void *data, size_t size) {
    if (size && fread(data, 1, size, stdin) != size) throw BadRequest;
}

template<class T> T number() {
    T value;
    readExact(&value, sizeof(value)); // Both supported CPUs are little-endian.
    return value;
}

std::string text(size_t limit) {
    auto length = number<uint32_t>();
    if (length > limit) throw BadRequest;
    std::string s(length, 0);
    readExact(s.data(), length);
    if (s.find('\0') != std::string::npos) throw BadRequest;
    return s;
}

UString unicode(const std::string &s) {
    UString out;
    if (!ConvertUTF8ToUnicode(AString(s.c_str()), out)) throw BadRequest;
    return out;
}

struct Item {
    std::string source;
    // Keep UTF-8 in the manifest. The SDK holds its own wide copy while writing.
    std::string name;
    uint64_t device, inode, size;
    int64_t mtime, mtimeNS, ctime, ctimeNS;
    bool folder;

    bool matches(int fd) const {
        struct stat st;
        return fstat(fd, &st) == 0 && S_ISREG(st.st_mode)
            && uint64_t(st.st_dev) == device && st.st_ino == inode
            && uint64_t(st.st_size) == size && st.st_mtimespec.tv_sec == mtime
            && st.st_mtimespec.tv_nsec == mtimeNS && st.st_ctimespec.tv_sec == ctime
            && st.st_ctimespec.tv_nsec == ctimeNS;
    }
};

struct Request {
    UInt32 level, dictionary, threads;
    bool hidden, verify;
    UString password;
    std::vector<Item> items;
    UInt64 total = 0;

    ~Request() { password.Wipe_and_Empty(); }

    Request() {
        if (number<uint32_t>() != 0x31575a4c) throw BadRequest;
        level = number<uint32_t>();
        dictionary = number<uint32_t>();
        threads = number<uint32_t>();
        hidden = number<uint8_t>() != 0;
        verify = number<uint8_t>() != 0;
        password = unicode(text(511));
        const auto count = number<uint32_t>();
        if (!count || count > 1000000 || (hidden && password.IsEmpty())
            || level > 9 || dictionary < 1 || dictionary > 8 || threads < 1 || threads > 2)
            throw BadRequest;
        if (!password.IsEmpty() && count > 100000) throw ResourceLimit;
        size_t remaining = 64u << 20; // LZW1 records, excluding the request header.
        items.reserve(count);
        for (UInt32 i = 0; i < count; ++i) {
            Item item;
            item.source = text(65535);
            item.name = text(65535);
            const size_t bytes = 65 + item.source.size() + item.name.size();
            if (bytes > remaining) throw ResourceLimit;
            remaining -= bytes;
            item.folder = number<uint8_t>() != 0;
            item.device = number<uint64_t>();
            item.inode = number<uint64_t>();
            item.size = number<uint64_t>();
            item.mtime = number<int64_t>();
            item.mtimeNS = number<int64_t>();
            item.ctime = number<int64_t>();
            item.ctimeNS = number<int64_t>();
            if (item.name.empty() || item.source.empty() || item.size > INT64_MAX - total)
                throw BadRequest;
            total += item.size;
            items.push_back(std::move(item));
        }
    }
};

struct Progress {
    char phase;
    UInt64 total;
    UInt64 last = UINT64_MAX;
    explicit Progress(char tag, UInt64 size): phase(tag), total(size) { report(0); }
    void report(UInt64 n) {
        // At most about 1000 messages per phase, also for very large files.
        n = std::min(n, total);
        if (last != UINT64_MAX && (n <= last || (n < total && n - last < total / 1000))) return;
        last = n;
        printf("%c%llu\n", phase, static_cast<unsigned long long>(last));
        fflush(stdout);
    }
};

struct Descriptor {
    int fd;
    explicit Descriptor(int f):fd(f) {}
    ~Descriptor() { if (fd >= 0) close(fd); }
    Descriptor(const Descriptor &) = delete;
    Descriptor &operator=(const Descriptor &) = delete;
    Descriptor(Descriptor &&other) noexcept: fd(std::exchange(other.fd, -1)) {}
    int finish() { return close(std::exchange(fd, -1)); }
    HRESULT seek(Int64 delta, UInt32 origin, UInt64 *position) {
        if (origin > 2) return E_INVALIDARG;
        const auto offset = lseek(fd, delta, origin);
        if (offset < 0) return E_FAIL;
        if (position) *position = offset;
        return S_OK;
    }
};

Z7_CLASS_IMP_IInStream(Input)
    Descriptor file;
    const Item *item;
    UInt64 position = 0;
public:
    Input(Descriptor &&fd, const Item *source): file(std::move(fd)), item(source) {}
};
Z7_COM7F_IMF(Input::Seek(Int64 offset, UInt32 origin, UInt64 *position)) {
    const auto result = file.seek(offset, origin, &this->position);
    if (result == S_OK && position) *position = this->position;
    return result;
}
Z7_COM7F_IMF(Input::Read(void *data, UInt32 size, UInt32 *processed)) {
    if (processed) *processed = 0;
    if (item) {
        if (position > item->size) { failure = Changed; return E_FAIL; }
        size = UInt32(std::min<UInt64>(size, item->size - position));
    }
    ssize_t n;
    do { n = read(file.fd, data, size); } while (n < 0 && errno == EINTR);
    if (n > 0) position += n;
    if (n < 0 || (!n && size && item && position != item->size)
        || (item && position == item->size && !item->matches(file.fd))) {
        if (item) failure = Changed;
        return E_FAIL;
    }
    if (processed) *processed = UInt32(n);
    return S_OK;
}

class Output final: public IOutStream, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_2(ISequentialOutStream, IOutStream)
public:
    Descriptor file;
    explicit Output(Descriptor &&fd): file(std::move(fd)) {}
};
Z7_COM7F_IMF(Output::Seek(Int64 offset, UInt32 origin, UInt64 *position)) {
    return file.seek(offset, origin, position);
}
Z7_COM7F_IMF(Output::SetSize(UInt64 size)) {
    return ftruncate(file.fd, size) == 0 ? S_OK : E_FAIL;
}
Z7_COM7F_IMF(Output::Write(const void *data, UInt32 size, UInt32 *processed)) {
    if (processed) *processed = 0;
    ssize_t n;
    do { n = write(file.fd, data, size); } while (n < 0 && errno == EINTR);
    if (n < 0 || (!n && size)) {
        if (errno == ENOSPC || errno == EDQUOT) failure = Capacity;
        return E_FAIL;
    }
    if (processed) *processed = UInt32(n);
    return S_OK;
}

class Update final: public IArchiveUpdateCallback, public ICryptoGetTextPassword2, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_2(IArchiveUpdateCallback, ICryptoGetTextPassword2)
    Z7_IFACE_COM7_IMP(IProgress)
    const Request &request;
    Progress progress;
public:
    explicit Update(const Request &r): request(r), progress('W', r.total) {}
};
Z7_COM7F_IMF(Update::SetTotal(UInt64)) { return S_OK; }
Z7_COM7F_IMF(Update::SetCompleted(const UInt64 *value)) {
    if (value) progress.report(*value);
    return S_OK;
}
Z7_COM7F_IMF(Update::GetUpdateItemInfo(UInt32, Int32 *data, Int32 *props, UInt32 *oldIndex)) {
    if (data) *data = 1;
    if (props) *props = 1;
    if (oldIndex) *oldIndex = UINT32_MAX;
    return S_OK;
}
Z7_COM7F_IMF(Update::GetProperty(UInt32 index, PROPID key, PROPVARIANT *value)) {
    if (index >= request.items.size()) return E_INVALIDARG;
    try {
        const auto &item = request.items[index];
        CPropVariant prop;
        switch (key) {
        case kpidPath: prop = unicode(item.name); break;
        case kpidSize: prop = UInt64(item.size); break;
        case kpidIsDir: prop = item.folder; break;
        case kpidAttrib: prop = UInt32(item.folder ? 0x10 : 0x20); break;
        case kpidIsAnti: prop = false; break;
        case kpidMTime: {
            UInt64 ticks = (UInt64(item.mtime) + 11644473600ULL) * 10000000 + item.mtimeNS / 100;
            prop = FILETIME{UInt32(ticks), UInt32(ticks >> 32)};
            break;
        }
        }
        prop.Detach(value);
        return S_OK;
    } catch (...) { return E_OUTOFMEMORY; }
}
Z7_COM7F_IMF(Update::GetStream(UInt32 index, ISequentialInStream **stream)) {
    *stream = nullptr;
    if (index >= request.items.size()) return E_INVALIDARG;
    const auto &item = request.items[index];
    if (item.folder) return S_OK;
    Descriptor fd(open(item.source.c_str(), O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW));
    if (fd.fd < 0 || !item.matches(fd.fd)) {
        failure = Changed;
        return E_ABORT;
    }
    auto *input = new(std::nothrow) Input(std::move(fd), &item);
    if (!input) return E_OUTOFMEMORY;
    *stream = input;
    (*stream)->AddRef();
    return S_OK;
}
Z7_COM7F_IMF(Update::SetOperationResult(Int32 result)) { return result == 0 ? S_OK : E_FAIL; }
Z7_COM7F_IMF(Update::CryptoGetTextPassword2(Int32 *defined, BSTR *password)) {
    *defined = !request.password.IsEmpty();
    return *defined ? StringToBstr(request.password, password) : S_OK;
}

class Check final: public IArchiveExtractCallback, public ICryptoGetTextPassword, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_2(IArchiveExtractCallback, ICryptoGetTextPassword)
    Z7_IFACE_COM7_IMP(IProgress)
    const Request &request;
public:
    Progress progress;
    UInt32 checked = 0;
    explicit Check(const Request &r): request(r), progress('V', r.total) {}
};
Z7_COM7F_IMF(Check::SetTotal(UInt64)) { return S_OK; }
Z7_COM7F_IMF(Check::SetCompleted(const UInt64 *n)) {
    if (n) progress.report(*n);
    return S_OK;
}
Z7_COM7F_IMF(Check::GetStream(UInt32, ISequentialOutStream **out, Int32)) {
    *out = nullptr; // Extract in test mode. Never materialize decoded files.
    return S_OK;
}
Z7_COM7F_IMF(Check::PrepareOperation(Int32)) { return S_OK; }
Z7_COM7F_IMF(Check::SetOperationResult(Int32 status)) {
    ++checked;
    return status == 0 ? S_OK : E_FAIL;
}
Z7_COM7F_IMF(Check::CryptoGetTextPassword(BSTR *password)) {
    return StringToBstr(request.password, password);
}

class OpenCallback final: public IArchiveOpenCallback, public ICryptoGetTextPassword, public CMyUnknownImp {
    Z7_IFACES_IMP_UNK_2(IArchiveOpenCallback, ICryptoGetTextPassword)
public:
    const Request &request;
    bool requested = false;
    explicit OpenCallback(const Request &r): request(r) {}
};
Z7_COM7F_IMF(OpenCallback::SetTotal(const UInt64 *, const UInt64 *)) { return S_OK; }
Z7_COM7F_IMF(OpenCallback::SetCompleted(const UInt64 *, const UInt64 *)) { return S_OK; }
Z7_COM7F_IMF(OpenCallback::CryptoGetTextPassword(BSTR *password)) {
    requested = true;
    return request.hidden ? StringToBstr(request.password, password) : E_ABORT;
}

int create(const Request &r, const char *path) {
    CMyComPtr<IOutArchive> writer;
    if (CreateObject(&format7z, &IID_IOutArchive, (void **)&writer) != S_OK) return OutputError;
    CMyComPtr<ISetProperties> props;
    if (writer.QueryInterface(IID_ISetProperties, &props) != S_OK) return OutputError;
    const wchar_t *names[] = {L"x", L"0", L"mt", L"s", L"he"};
    auto method = L"LZMA2:d=" + std::to_wstring(r.dictionary) + L"m";
    CPropVariant values[] = {r.level, method.c_str(), r.threads, L"64m", r.hidden};
    if (props->SetProperties(names, values, 5) != S_OK) return BadRequest;
    Descriptor fd(open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600));
    if (fd.fd < 0) return errno == ENOSPC ? Capacity : OutputError;
    auto *sink = new Output(std::move(fd));
    CMyComPtr<IOutStream> out = sink;
    CMyComPtr<IArchiveUpdateCallback> cb = new Update(r);
    const HRESULT result = writer->UpdateItems(out, UInt32(r.items.size()), cb);
    if (sink->file.finish() || result != S_OK) return failure;
    return 0;
}

int verify(const Request &r, const char *path) {
    CMyComPtr<IInArchive> reader;
    if (CreateObject(&format7z, &IID_IInArchive, (void **)&reader) != S_OK) return VerificationError;
    Descriptor fd(open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC));
    if (fd.fd < 0) return VerificationError;
    CMyComPtr<IInStream> stream = new Input(std::move(fd), nullptr);
    auto *opener = new OpenCallback(r);
    CMyComPtr<IArchiveOpenCallback> op = opener;
    auto *checker = new Check(r);
    CMyComPtr<IArchiveExtractCallback> cb = checker;
    UInt32 count = 0;
    if (reader->Open(stream, nullptr, op) != S_OK || opener->requested != r.hidden ||
        reader->GetNumberOfItems(&count) != S_OK || count != r.items.size()) return VerificationError;
    // The handler may reorder files into solid blocks. Match by exact archive name.
    std::unordered_map<std::string_view, const Item *> expected;
    expected.reserve(count);
    for (const auto &item : r.items)
        expected.emplace(item.name, &item);
    UString wide;
    AString utf8;
    for (UInt32 i = 0; i < count; ++i) {
        CPropVariant name, folder, size, encrypted;
        if (reader->GetProperty(i, kpidPath, &name) != S_OK || name.vt != VT_BSTR || !name.bstrVal
            || reader->GetProperty(i, kpidIsDir, &folder) != S_OK || folder.vt != VT_BOOL
            || reader->GetProperty(i, kpidSize, &size) != S_OK || size.vt != VT_UI8)
            return VerificationError;
        wide.SetFromBstr(name.bstrVal);
        ConvertUnicodeToUTF8(wide, utf8);
        auto it = expected.find(std::string_view(utf8.Ptr(), utf8.Len()));
        if (it == expected.end() || it->second->folder != (folder.boolVal != 0)
            || it->second->size != size.uhVal.QuadPart) return VerificationError;
        if (it->second->size && (reader->GetProperty(i, kpidEncrypted, &encrypted) != S_OK
            || encrypted.vt != VT_BOOL || (encrypted.boolVal != 0) != !r.password.IsEmpty()))
            return VerificationError;
        expected.erase(it);
    }
    if (!expected.empty()) return VerificationError;
    if (r.verify && (reader->Extract(nullptr, UINT32_MAX, 1, cb) != S_OK || checker->checked != count))
        return VerificationError;
    if (reader->Close() != S_OK) return VerificationError;
    if (r.verify) checker->progress.report(r.total);
    return 0;
}
}

#include "SevenZipReader.inc"

int main(int argc, char **argv) {
    try {
        if (argc == 2 && (!strcmp(argv[1], "read-list") || !strcmp(argv[1], "read-extract")))
            return readArchive(!strcmp(argv[1], "read-extract"));
        if (argc == 3 && !strcmp(argv[1], "write")) {
            Request request;
            const int result = create(request, argv[2]);
            return result ? result : verify(request, argv[2]);
        }
        if (argc != 2) return BadRequest;
        Request request;
        const int status = create(request, argv[1]);
        return status ? status : verify(request, argv[1]);
    } catch (Status status) { return status; }
      catch (ReadStatus status) { return status; }
      catch (const std::bad_alloc &) { return ResourceLimit; }
      catch (...) { return OutputError; }
}
