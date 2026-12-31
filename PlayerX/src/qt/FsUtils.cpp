/**
 * FsUtils.cpp — 见 FsUtils.h
 */
#include "FsUtils.h"

#include <QtGlobal>        // 提供 Q_OS_MACOS / Q_OS_WIN 等平台宏（下面 #if 用到）
#include <QCollator>
#include <QDesktopServices>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QSet>
#include <QStandardPaths>
#include <QStringList>
#include <QTextStream>
#include <QUrl>

// ── 多选文件夹：平台原生实现的前向声明 ───────────────────────────
// 仅 macOS 走原生 NSOpenPanel（FsUtils_mac.mm），Windows / Linux 等其他平台
// 统一使用 Qt 自绘 QFileDialog 兜底（见下文 fallback 实现）—— Windows 端
// 此前尝试过的 IFileOpenDialog "文件模式 + 多选 + 目录校验" 方案在实测中
// 表现不稳定（用户反馈一个文件夹都无法选中），暂回退到与 Linux 一致的
// Qt 自绘方案。
#if defined(Q_OS_MACOS)
namespace rbqt {
    QStringList pickMultipleFoldersNative(const QString& title,
                                          const QString& startPath);
}
#else
// 非 macOS 平台需要 QFileDialog 自绘头
#  include <QFileDialog>
#  include <QListView>
#  include <QTreeView>
#endif

namespace rbqt {

// 视频扩展名白名单（与项目其他位置 FileDialog.nameFilters 大致对齐，并补齐常见容器）。
// 全部小写；匹配时统一转小写。
static const QStringList kVideoExts = {
    "mp4", "mov", "mkv", "avi", "webm", "flv", "ts", "m4v", "wmv",
    "mpg", "mpeg", "m2ts", "mts", "vob", "ogv", "3gp", "asf",
    // 原始码流与 YUV 序列也允许（rb_demuxer 支持 rawvideo / y4m）
    "h264", "h265", "hevc", "264", "265", "y4m", "yuv",
    // VVC / H.266 裸流（RBStreamBridge_raw 已实现 annexb fallback）
    "266", "h266", "vvc",
    // 其他常见原始码流与容器
    "av1", "ivf", "obu", "avc", "m2v", "mpv", "m1v", "stream", "bin"
};

static bool isVideoFile(const QFileInfo& fi) {
    if (!fi.isFile()) return false;
    const QString suf = fi.suffix().toLower();
    if (suf.isEmpty()) return false;
    for (const auto& e : kVideoExts) {
        if (suf == e) return true;
    }
    return false;
}

// 图片扩展名白名单（常见栅格格式）。
static const QStringList kImageExts = {
    "png", "jpg", "jpeg", "bmp", "webp", "tiff", "tif",
    "gif", "svg", "heic", "heif", "avif"
};

static bool isImageFileInfo(const QFileInfo& fi) {
    if (!fi.isFile()) return false;
    const QString suf = fi.suffix().toLower();
    if (suf.isEmpty()) return false;
    for (const auto& e : kImageExts) {
        if (suf == e) return true;
    }
    return false;
}

bool FsUtils::isImageFile(const QString& path) const {
    return isImageFileInfo(QFileInfo(path));
}

// macOS 隐私（TCC）受保护的家目录子目录：递归扫描时直接跳过，避免触发
// 系统权限弹窗（"想要访问您的照片 / 音乐 / 桌面 / 文稿 / 下载"等）。
// 仅当这些目录是"扫描根目录的子目录"时才会走到这里并跳过；用户显式选择的
// 根目录本身不经过此拦截（例如用户直接选 ~/Downloads 时仍会正常扫描其内容）。
// macOS 家目录下这些目录在磁盘上的真实名称固定为英文（Finder 显示的是本地化名），
// 故按英文名做大小写不敏感匹配是可靠的。
static bool isProtectedDir(const QFileInfo& fi) {
#if defined(Q_OS_MACOS)
    static const QStringList kProtected = {
        "Desktop", "Documents", "Downloads", "Library",
        "Movies", "Music", "Pictures",
        ".Trash"  // 废纸篓：递归扫描无意义，且可能很大拖慢启动
    };
    const QString name = fi.fileName();
    for (const auto& p : kProtected) {
        if (name.compare(p, Qt::CaseInsensitive) == 0) return true;
    }
#else
    Q_UNUSED(fi);
#endif
    return false;
}

static QString urlToLocal(const QUrl& url) {
    if (url.isLocalFile()) return url.toLocalFile();
    // 兼容 QML DropArea 传入的 file:// URL 字符串
    QString s = url.toString();
    if (s.startsWith("file://")) {
        QUrl u(s);
        if (u.isLocalFile()) return u.toLocalFile();
    }
    return s;
}

bool FsUtils::isImageFileUrl(const QUrl& url) const {
    return isImageFile(urlToLocal(url));
}

QStringList FsUtils::scanVideoFolderPath(const QString& dirPath, bool recursive) const {
    QStringList out;
    if (dirPath.isEmpty()) return out;
    QFileInfo dirFi(dirPath);
    if (!dirFi.exists() || !dirFi.isDir()) return out;

    QSet<QString> seen;         // 文件去重（极少数情况下可能重复返回）
    QSet<QString> visitedDirs;  // 目录去重（防符号链接环）

    // 手动栈式递归（DFS），替代原来的 QDirIterator::Subdirectories：
    // 递归进入子目录前先做"受保护目录"拦截（见 isProtectedDir），避免扫描器
    // 闯入 macOS TCC 隐私目录（~/Music、~/Pictures、~/Desktop、~/Documents、
    // ~/Downloads 等）。否则一旦进入这些目录，macOS 就会弹出"访问相册 / 音乐 /
    // 桌面 / 文稿 / 下载"等权限确认 —— 尤其当历史记录里存的是 home 目录 ~
    // 时，整树递归会触发一连串弹窗并拖慢启动。
    QStringList stack;
    stack << dirPath;

    while (!stack.isEmpty()) {
        const QString cur = stack.takeLast();
        QString canon = QFileInfo(cur).canonicalFilePath();
        if (canon.isEmpty()) canon = QDir(cur).absolutePath();
        if (visitedDirs.contains(canon)) continue;
        visitedDirs.insert(canon);

        QDir d(cur);
        const auto entries = d.entryInfoList(
            QDir::Files | QDir::Dirs | QDir::NoDotAndDotDot | QDir::Readable,
            QDir::Name);
        for (const QFileInfo& fi : entries) {
            if (fi.isDir()) {
                if (!recursive) continue;
                if (isProtectedDir(fi)) continue;  // 关键：拦截 TCC 受保护目录
                stack << fi.absoluteFilePath();
            } else if (isVideoFile(fi)) {
                const QString abs = fi.absoluteFilePath();
                if (seen.contains(abs)) continue;
                seen.insert(abs);
                out << abs;
            }
        }
    }
    // 自然序排序：让 "1.mp4 < 2.mp4 < 10.mp4"，而不是字典序的 "1 < 10 < 2"。
    // 与 macOS Finder / Windows Explorer 行为一致，避免用户预览到的顺序
    // 与图集/帧号顺序错位。注意：路径里只有最后一级文件名才是用户感知的，
    // 但 QCollator 直接比整条路径也是稳定的（同目录下前缀相同，比较只发生
    // 在文件名段；跨目录下父目录段优先决定顺序，仍然合理）。
    QCollator coll;
    coll.setNumericMode(true);
    coll.setCaseSensitivity(Qt::CaseInsensitive);
    std::sort(out.begin(), out.end(),
              [&coll](const QString& a, const QString& b) {
                  return coll.compare(a, b) < 0;
              });
    return out;
}

QStringList FsUtils::scanVideoFolder(const QUrl& dir, bool recursive) const {
    return scanVideoFolderPath(urlToLocal(dir), recursive);
}

QStringList FsUtils::scanImageFolderPath(const QString& dirPath, bool recursive) const {
    QStringList out;
    if (dirPath.isEmpty()) return out;
    QFileInfo dirFi(dirPath);
    if (!dirFi.exists() || !dirFi.isDir()) return out;

    QSet<QString> seen;
    QSet<QString> visitedDirs;

    QStringList stack;
    stack << dirPath;

    while (!stack.isEmpty()) {
        const QString cur = stack.takeLast();
        QString canon = QFileInfo(cur).canonicalFilePath();
        if (canon.isEmpty()) canon = QDir(cur).absolutePath();
        if (visitedDirs.contains(canon)) continue;
        visitedDirs.insert(canon);

        QDir d(cur);
        const auto entries = d.entryInfoList(
            QDir::Files | QDir::Dirs | QDir::NoDotAndDotDot | QDir::Readable,
            QDir::Name);
        for (const QFileInfo& fi : entries) {
            if (fi.isDir()) {
                if (!recursive) continue;
                if (isProtectedDir(fi)) continue;
                stack << fi.absoluteFilePath();
            } else if (isImageFileInfo(fi)) {
                const QString abs = fi.absoluteFilePath();
                if (seen.contains(abs)) continue;
                seen.insert(abs);
                out << abs;
            }
        }
    }
    QCollator coll;
    coll.setNumericMode(true);
    coll.setCaseSensitivity(Qt::CaseInsensitive);
    std::sort(out.begin(), out.end(),
              [&coll](const QString& a, const QString& b) {
                  return coll.compare(a, b) < 0;
              });
    return out;
}

bool FsUtils::isDirectoryPath(const QString& path) const {
    if (path.isEmpty()) return false;
    QFileInfo fi(path);
    return fi.exists() && fi.isDir();
}

bool FsUtils::isDirectory(const QUrl& url) const {
    return isDirectoryPath(urlToLocal(url));
}

QList<QUrl> FsUtils::toFileUrls(const QStringList& paths) const {
    QList<QUrl> out;
    out.reserve(paths.size());
    for (const auto& p : paths) {
        if (p.isEmpty()) continue;
        out << QUrl::fromLocalFile(p);
    }
    return out;
}

QStringList FsUtils::filterByKeyword(const QStringList& paths, const QString& keyword) const {
    const QString kw = keyword.trimmed().toLower();
    if (kw.isEmpty()) return paths;
    QStringList out;
    out.reserve(paths.size());
    for (const auto& p : paths) {
        if (p.toLower().contains(kw)) out << p;
    }
    return out;
}

QString FsUtils::fileName(const QString& path) const {
    if (path.isEmpty()) return {};
    return QFileInfo(path).fileName();
}

qint64 FsUtils::fileSize(const QString& path) const {
    if (path.isEmpty()) return 0;
    QFileInfo fi(path);
    if (!fi.exists() || !fi.isFile()) return 0;
    return fi.size();
}

QString FsUtils::fileModified(const QString& path) const {
    if (path.isEmpty()) return {};
    QFileInfo fi(path);
    if (!fi.exists()) return {};
    return fi.lastModified().toString("yyyy-MM-dd HH:mm:ss");
}

QString FsUtils::urlToLocalFile(const QUrl& url) const {
    return urlToLocal(url);
}

// ── 应用级 cache 目录 + 通用文本读写 ─────────────────────────────

QString FsUtils::appCacheDir() const {
    // QStandardPaths::CacheLocation 已自带应用名后缀（依赖
    // QCoreApplication::applicationName/organizationName，在 main.cpp 已设置）。
    //   macOS:   ~/Library/Caches/PlayerX
    //   Windows: %LOCALAPPDATA%/PlayerX/cache
    //   Linux:   ~/.cache/PlayerX
    QString dir = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (dir.isEmpty()) {
        // 极端兜底：落到家目录下 .playerx_cache
        dir = QDir::homePath() + "/.playerx_cache";
    }
    QDir d(dir);
    if (!d.exists()) d.mkpath(".");
    // 规范化：去尾部斜杠
    while (dir.endsWith('/') || dir.endsWith('\\')) dir.chop(1);
    return dir;
}

bool FsUtils::writeTextFile(const QString& filePath, const QString& text) const {
    if (filePath.isEmpty()) return false;
    QFileInfo fi(filePath);
    QDir parent = fi.absoluteDir();
    if (!parent.exists()) {
        if (!parent.mkpath(".")) return false;
    }
    QFile f(filePath);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate)) return false;
    const QByteArray bytes = text.toUtf8();
    qint64 n = f.write(bytes);
    f.close();
    return n == bytes.size();
}

bool FsUtils::writeBinaryFile(const QString& filePath, const QString& base64Data) const {
    if (filePath.isEmpty() || base64Data.isEmpty()) return false;
    QFileInfo fi(filePath);
    QDir parent = fi.absoluteDir();
    if (!parent.exists()) {
        if (!parent.mkpath(".")) return false;
    }
    const QByteArray bytes = QByteArray::fromBase64(base64Data.toLatin1());
    if (bytes.isEmpty()) return false;
    QFile f(filePath);
    if (!f.open(QIODevice::WriteOnly | QIODevice::Truncate)) return false;
    qint64 n = f.write(bytes);
    f.close();
    return n == bytes.size();
}

QString FsUtils::downloadsDir() const {
    // QStandardPaths::DownloadLocation 在 Qt6 各平台均有正确实现
    QString dir = QStandardPaths::writableLocation(QStandardPaths::DownloadLocation);
    if (dir.isEmpty()) dir = QDir::homePath() + "/Downloads";
    return dir;
}

QString FsUtils::readTextFile(const QString& filePath) const {
    if (filePath.isEmpty()) return {};
    QFile f(filePath);
    if (!f.exists()) return {};
    if (!f.open(QIODevice::ReadOnly)) return {};
    const QByteArray bytes = f.readAll();
    f.close();
    return QString::fromUtf8(bytes);
}

bool FsUtils::fileExists(const QString& filePath) const {
    if (filePath.isEmpty()) return false;
    return QFileInfo::exists(filePath);
}

// ── 日志目录 + 文件管理器揭示 ────────────────────────────────

QString FsUtils::appLogDir() const {
    // 落在 cache 目录下的 logs 子目录：用户感知一致、清理方便、跨平台规范。
    QString dir = appCacheDir() + "/logs";
    QDir d(dir);
    if (!d.exists()) d.mkpath(".");
    return dir;
}

bool FsUtils::revealInFileManager(const QString& path) const {
    if (path.isEmpty()) return false;
    QFileInfo fi(path);
    // 不存在则尝试打开父目录（兜底，避免点完按钮无反应）
    if (!fi.exists()) {
        QFileInfo parent(fi.absolutePath());
        if (!parent.exists()) return false;
#if defined(Q_OS_MACOS)
        QProcess::startDetached("open", { parent.absoluteFilePath() });
#elif defined(Q_OS_WIN)
        QProcess::startDetached("explorer", { QDir::toNativeSeparators(parent.absoluteFilePath()) });
#else
        QDesktopServices::openUrl(QUrl::fromLocalFile(parent.absoluteFilePath()));
#endif
        return true;
    }

#if defined(Q_OS_MACOS)
    // Finder reveal：选中目标项
    if (fi.isDir()) {
        QProcess::startDetached("open", { fi.absoluteFilePath() });
    } else {
        QProcess::startDetached("open", { "-R", fi.absoluteFilePath() });
    }
    return true;
#elif defined(Q_OS_WIN)
    // explorer /select, "C:\path\to\file"  必须用反斜杠
    if (fi.isDir()) {
        QProcess::startDetached("explorer", { QDir::toNativeSeparators(fi.absoluteFilePath()) });
    } else {
        QStringList args;
        args << QString("/select,") + QDir::toNativeSeparators(fi.absoluteFilePath());
        QProcess::startDetached("explorer", args);
    }
    return true;
#else
    // Linux：尝试 xdg-open 父目录（多数 DE 不支持 select）
    if (fi.isDir()) {
        QDesktopServices::openUrl(QUrl::fromLocalFile(fi.absoluteFilePath()));
    } else {
        QDesktopServices::openUrl(QUrl::fromLocalFile(fi.absolutePath()));
    }
    return true;
#endif
}

// ── 多选文件夹对话框 ────────────────────────────────────────────
//
// 平台分发：
//   · macOS   → FsUtils_mac.mm 里直接调 Cocoa NSOpenPanel
//               （canChooseDirectories=YES + allowsMultipleSelection=YES）。
//               UI 完全是用户熟悉的 Finder 原生面板。
//   · Windows / 其他 → Qt 自绘 QFileDialog
//               （DontUseNativeDialog + ExtendedSelection），需要 Qt6::Widgets。
//               说明：Windows shell 的 IFileOpenDialog 在 PICKFOLDERS 模式下
//               强制单选；尝试过"文件模式 + 多选 + OnFileOk 目录校验"绕道方案，
//               但实测下用户无法正常选中目录，故回退到 Qt 自绘方案，与 Linux
//               兜底实现合并为同一条代码路径，行为更稳定。
//
// 行为约定（与平台无关）：
//   · 用户取消 / 没选任何项 → 返回空列表；
//   · 仅返回真实存在的目录绝对路径；
//   · title 为空使用默认 "选择文件夹（可多选）"；
//   · startPath 为空 / 不存在 → HOME。
QStringList FsUtils::pickMultipleFolders(const QString& title,
                                          const QString& startPath) const {
#if defined(Q_OS_MACOS)
    // macOS 平台原生实现：UI 与 Finder 完全一致，零额外依赖。
    return pickMultipleFoldersNative(title, startPath);
#else
    // ── Windows / Linux / 其他兜底：Qt 自绘 QFileDialog ──
    QStringList result;

    QString start = startPath;
    if (start.isEmpty() || !QFileInfo(start).isDir()) {
        start = QDir::homePath();
    }

    QFileDialog dlg(nullptr,
                    title.isEmpty() ? QStringLiteral("选择文件夹（可多选）")
                                    : title,
                    start);
    dlg.setOption(QFileDialog::DontUseNativeDialog, true);
    dlg.setFileMode(QFileDialog::Directory);
    dlg.setOption(QFileDialog::ShowDirsOnly, true);

    if (auto* lv = dlg.findChild<QListView*>("listView")) {
        lv->setSelectionMode(QAbstractItemView::ExtendedSelection);
    }
    if (auto* tv = dlg.findChild<QTreeView*>()) {
        tv->setSelectionMode(QAbstractItemView::ExtendedSelection);
    }

    if (dlg.exec() != QDialog::Accepted) return result;

    const QStringList sel = dlg.selectedFiles();
    result.reserve(sel.size());
    for (const QString& p : sel) {
        if (p.isEmpty()) continue;
        QFileInfo fi(p);
        if (!fi.exists() || !fi.isDir()) continue;
        result << fi.absoluteFilePath();
    }
    return result;
#endif
}

// ── ZIP 解压（异步，平台命令实现）────────────────────────────────────────
void FsUtils::extractZipAsync(const QString& zipPath, const QString& destDir) {
    if (m_zipProc) {
        emit zipExtracted(false, destDir, QStringLiteral("已有解压任务进行中"));
        return;
    }
    if (zipPath.isEmpty() || !QFileInfo::exists(zipPath)) {
        emit zipExtracted(false, destDir, QStringLiteral("zip 文件不存在：%1").arg(zipPath));
        return;
    }
    if (destDir.isEmpty()) {
        emit zipExtracted(false, destDir, QStringLiteral("解压目标目录为空"));
        return;
    }
    QDir().mkpath(destDir);

    QString program;
    QStringList args;
#if defined(Q_OS_MACOS)
    // ditto 是 macOS 自带工具，-x -k 解压 pkzip，自动处理资源叉/隔离属性
    program = QStringLiteral("ditto");
    args << QStringLiteral("-x") << QStringLiteral("-k") << zipPath << destDir;
#elif defined(Q_OS_WIN)
    program = QStringLiteral("powershell");
    args << QStringLiteral("-NoProfile") << QStringLiteral("-NonInteractive")
         << QStringLiteral("-Command")
         << QStringLiteral("Expand-Archive -LiteralPath '%1' -DestinationPath '%2' -Force")
                .arg(QString(zipPath).replace(QLatin1Char('\''), QStringLiteral("''")),
                     QString(destDir).replace(QLatin1Char('\''), QStringLiteral("''")));
#else
    program = QStringLiteral("unzip");
    args << QStringLiteral("-o") << zipPath << QStringLiteral("-d") << destDir;
#endif

    m_zipProc = new QProcess(this);
    QProcess* proc = m_zipProc;
    QObject::connect(proc, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                     this, [this, proc, destDir](int exitCode, QProcess::ExitStatus) {
        const QString errOut = QString::fromLocal8Bit(proc->readAllStandardError()).trimmed();
        proc->deleteLater();
        if (m_zipProc == proc) m_zipProc = nullptr;
        if (exitCode == 0) {
            emit zipExtracted(true, destDir, QString());
        } else {
            emit zipExtracted(false, destDir,
                errOut.isEmpty() ? QStringLiteral("解压命令退出码 %1").arg(exitCode) : errOut);
        }
    });
    proc->start(program, args);
}

bool FsUtils::removeDirRecursively(const QString& path) const {
    if (path.isEmpty()) return false;
    QDir d(path);
    if (!d.exists()) return false;
    return d.removeRecursively();
}

bool FsUtils::renamePath(const QString& src, const QString& dst) const {
    if (src.isEmpty() || dst.isEmpty()) return false;
    if (!QFileInfo::exists(src)) return false;
    return QDir().rename(src, dst);
}

QStringList FsUtils::listSubDirs(const QString& dirPath) const {
    QStringList out;
    if (dirPath.isEmpty()) return out;
    QDir d(dirPath);
    if (!d.exists()) return out;
    const auto entries = d.entryInfoList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
    out.reserve(entries.size());
    for (const auto& e : entries) out << e.absoluteFilePath();
    return out;
}

QString FsUtils::homeDir() const {
    return QDir::homePath();
}

} // namespace rbqt
