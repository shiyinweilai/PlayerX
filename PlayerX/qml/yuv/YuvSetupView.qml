// YuvSetupView.qml — YUV 分析视图（从 Main.qml 拆分）
// 两阶段架构：setup 参数输入 + render 沉浸渲染
// 用法：在 Main.qml 中实例化，由外部设置 anchors 和 visible 即可。

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import PlayerX 1.0
import PlayerX.ImageTools 1.0

Item {
    id: yuvView
    clip: true

    // ── 布局属性（暴露给顶部菜单 / 全局快捷键读写）──
    // 这三个是唯一数据源，通过下方 Binding 单向下推给 Loader 内的 YuvWindow。
    property string layoutMode: "auto"
    property int gridColumns: 0
    property int carouselIndex: 0
    // 只读：菜单用它判断 enabled / 轮播边界。声明 readonly 避免被命令式赋值
    // 摧毁绑定（曾因此导致 Repeater model 冻结、画面全黑）。
    readonly property int openSlotCount: YuvBridge.slotCount

    // 通道数变化（关闭文件 / 新开文件）时钳制轮播索引，避免越界指向
    // 已不存在的 slot → frameImage() 返回空图 → 画面全黑。
    onOpenSlotCountChanged: {
        if (carouselIndex >= openSlotCount)
            carouselIndex = Math.max(0, openSlotCount - 1)
    }

    // ── 供顶部菜单「YUV 分析 ▸ 打开 YUV 文件/文件夹」调用的入口 ──
    // 仅触发本模块自带的 FileDialog / FolderDialog（见下方 yuvSetupView 内），
    // 与「播放对比」的视频打开入口（addDialog / multiGroupDialog）完全隔离。
    // 打开前先回填上次选中的目录（持久化在 YuvBridge），避免首次按下就跳到根目录。
    function openFileDialog() {
        const last = YuvBridge.lastOpenedFolder()
        if (last && last.length > 0) yuvSetupFileDialog.currentFolder = "file://" + last
        yuvSetupFileDialog.open()
    }
    function openFolderDialog() {
        const last = YuvBridge.lastOpenedFolder()
        if (last && last.length > 0) yuvSetupFolderDialog.currentFolder = "file://" + last
        yuvSetupFolderDialog.open()
    }

    // ── 路径工具函数（兼容 Windows / macOS / Linux）──
    // 使用 Fs.urlToLocalFile() 转换 file:// URL 为本地路径（与播放对比一致）
    // 跨平台正确：macOS → "/Users/..."，Windows → "C:/Users/..."
    function normalizeFilePath(urlOrStr) {
        // 如果是 file:// URL，走 C++ 的 QUrl::toLocalFile()
        const s = String(urlOrStr)
        if (s.indexOf("file://") === 0) {
            return Fs.urlToLocalFile(urlOrStr)
        }
        // 非 URL 的普通路径字符串，统一分隔符
        return s.replace(/\\/g, "/")
    }

    // 从绝对路径中提取文件名
    function fileBasename(path) {
        const p = String(path).replace(/\\/g, "/")
        const idx = p.lastIndexOf('/')
        return idx >= 0 ? p.substring(idx + 1) : p
    }
    // 从绝对路径中提取目录部分
    function fileDir(path) {
        const p = String(path).replace(/\\/g, "/")
        const idx = p.lastIndexOf('/')
        return idx >= 0 ? p.substring(0, idx) : ""
    }
    // 格式化文件大小
    function formatFileSize(bytes) {
        if (bytes <= 0) return "—"
        if (bytes >= 1048576) return (bytes / 1048576).toFixed(2) + " MB"
        if (bytes >= 1024) return (bytes / 1024).toFixed(1) + " KB"
        return bytes + " B"
    }

    // Ctrl+A 全选 / 取消全选（仅 setup 阶段生效）
    Shortcut {
        sequence: StandardKey.SelectAll
        enabled: YuvBridge.slotCount === 0 && yuvSetupView.fileList.length > 0
        onActivated: yuvSetupView._toggleSelectAll()
    }

    // ── 参数输入主界面（setup） ────────────────────────────────
    Item {
        id: yuvSetupView
        // 文件列表（多选文件或文件夹扫描结果）
        property var fileList: []
        property int selectedIndex: -1
        // 多选集合（Ctrl+Click / Shift+Click / 全选），替代旧的 checkbox checkedList
        property var _selectedFiles: ({})
        property bool _selectAllChecked: false
        property int _anchorIndex: -1
        // 文件信息缓存 { path: { fileSize, fileModified } }
        property var _fileInfoCache: ({})
        // 视图模式：false=列表（默认）/ true=网格（文件夹式缩略图预览）
        property bool gridView: true
        // 排序方式：0=加入时间（最新在前，默认）/ 1=名称 A→Z / 2=名称 Z→A
        //           3=修改时间 新→旧 / 4=修改时间 旧→新
        property int sortMode: 0
        readonly property var sortOptions: [
            { mode: 0, label: "时间 ↓（最新加入在前）", short: "时间 ↓" },
            { mode: 1, label: "名称升序", short: "升序" },
            { mode: 2, label: "名称降序", short: "降序" },
            { mode: 3, label: "修改时间 新→旧", short: "修改 ↓" },
            { mode: 4, label: "修改时间 旧→新", short: "修改 ↑" }
        ]
        readonly property string sortLabel: sortOptions[sortMode].short
        property bool batchExporting: false
        property string batchExportStatus: ""
        property string batchExportPath: ""
        property bool batchExportOk: false
        property real batchExportRatio: 0
        property int batchExportFirstUi: 1
        property int batchExportLastUi: 0
        property int batchExportGopSize: 32
        property bool batchExpGop: true
        property bool batchExpHistSummary: true
        property bool batchExpHistBins: false
        property bool batchExpGradient: true
        property bool batchExpFeatures: true

        // 按当前 sortMode 返回有序的展示列表（用于驱动 ListView.model）。
        //   - 添加顺序：保持原始顺序
        //   - 名称 A→Z / Z→A：按 basename 不区分大小写排序
        readonly property var sortedFileList: {
            const arr = fileList.slice()
            if (sortMode === 1) {
                arr.sort(function(a, b) {
                    const A = String(a).toLowerCase(), B = String(b).toLowerCase()
                    const ai = A.lastIndexOf("/"), bi = B.lastIndexOf("/")
                    const an = (ai >= 0 ? A.substring(ai + 1) : A)
                    const bn = (bi >= 0 ? B.substring(bi + 1) : B)
                    if (an < bn) return -1
                    if (an > bn) return 1
                    return 0
                })
            } else if (sortMode === 2) {
                arr.sort(function(a, b) {
                    const A = String(a).toLowerCase(), B = String(b).toLowerCase()
                    const ai = A.lastIndexOf("/"), bi = B.lastIndexOf("/")
                    const an = (ai >= 0 ? A.substring(ai + 1) : A)
                    const bn = (bi >= 0 ? B.substring(bi + 1) : B)
                    if (an < bn) return 1
                    if (an > bn) return -1
                    return 0
                })
            } else if (sortMode === 3 || sortMode === 4) {
                // 修改时间：用 _fileInfoCache（Fs.fileModified 字符串可直接字典序比较）
                const sign = sortMode === 3 ? -1 : 1
                const cache = _fileInfoCache
                arr.sort(function(a, b) {
                    const ta = (cache[a] && cache[a].fileModified) ? String(cache[a].fileModified) : ""
                    const tb = (cache[b] && cache[b].fileModified) ? String(cache[b].fileModified) : ""
                    if (ta < tb) return sign
                    if (ta > tb) return -sign
                    return 0
                })
            }
            return arr
        }

        function _indexInFileList(path) {
            return fileList.indexOf(path)
        }

        // ── 文件夹式多选逻辑（与码流分析一致）──
        // 选中数量
        function _selectedCount() {
            return Object.keys(_selectedFiles).length
        }
        // 获取选中的文件路径列表（保持 fileList 顺序）
        function _selectedPaths() {
            var paths = []
            for (var i = 0; i < fileList.length; ++i) {
                if (_selectedFiles[fileList[i]]) paths.push(fileList[i])
            }
            return paths
        }
        function _isAllSelected() {
            if (fileList.length === 0) return false
            for (var i = 0; i < fileList.length; ++i) {
                if (!_selectedFiles[fileList[i]]) return false
            }
            return true
        }
        // 点击文件列表以外的任意非交互区域 → 取消选中（对齐 Windows 文件夹行为）。
        function _clearSelection() {
            _selectedFiles = ({})
            _selectAllChecked = false
            _anchorIndex = -1
            selectedIndex = -1
        }

        // 行点击：根据修饰键决定单选 / Ctrl多选 / Shift范围选
        function _onFileClicked(idx, modifiers) {
            if (idx < 0 || idx >= fileList.length) return
            const path = fileList[idx]
            const ctrl = (modifiers & Qt.ControlModifier) !== 0
            const shift = (modifiers & Qt.ShiftModifier) !== 0

            if (shift && _anchorIndex >= 0) {
                var s = Object.assign({}, _selectedFiles)
                var lo = Math.min(_anchorIndex, idx)
                var hi = Math.max(_anchorIndex, idx)
                for (var i = lo; i <= hi; ++i)
                    s[fileList[i]] = true
                _selectedFiles = s
            } else if (ctrl) {
                var s2 = Object.assign({}, _selectedFiles)
                if (s2[path]) delete s2[path]
                else s2[path] = true
                _selectedFiles = s2
                _anchorIndex = idx
            } else {
                var s3 = {}
                s3[path] = true
                _selectedFiles = s3
                _anchorIndex = idx
            }
            _selectAllChecked = _isAllSelected()
            // 同步 selectedIndex 驱动右侧参数面板
            selectedIndex = idx
        }
        // 全选 / 全不选
        function _toggleSelectAll() {
            if (_isAllSelected()) {
                _selectedFiles = ({})
                _selectAllChecked = false
            } else {
                var s = {}
                for (var i = 0; i < fileList.length; ++i)
                    s[fileList[i]] = true
                _selectedFiles = s
                _selectAllChecked = true
            }
        }
        // 批量加载文件大小/修改时间（通过 Fs 工具类）
        function _batchLoadFileInfo() {
            for (var i = 0; i < fileList.length; ++i) {
                var p = fileList[i]
                if (_fileInfoCache[p]) continue
                try {
                    var sz = Fs.fileSize(p)
                    var mt = Fs.fileModified(p)
                    _fileInfoCache[p] = { fileSize: sz, fileModified: mt }
                } catch (e) {
                    _fileInfoCache[p] = { fileSize: 0, fileModified: "" }
                }
            }
            _fileInfoCache = Object.assign({}, _fileInfoCache)
        }

        // ── 缩略图缓存（网格视图）：path → QImage ──
        // 解码在 C++ QtConcurrent 线程池并行进行（requestYuvFileThumbs），
        // 每张完成后经 yuvFileThumbReady 信号回填；UI 线程只做缓存赋值。
        property var _thumbCache: ({})
        property int _thumbToken: 0   // 缓存代际：列表重建时 +1，作废在途结果
        function _requestThumb(path) {
            if (_thumbCache[path] !== undefined) return
            _thumbCache[path] = null  // 占位，避免重复请求
        }
        function _requestAllThumbs() {
            const missing = []
            for (let i = 0; i < fileList.length; ++i)
                if (_thumbCache[fileList[i]] === undefined) missing.push(fileList[i])
            if (missing.length === 0) return
            const token = ++_thumbToken
            // 重置代际后整体重发一次（在途的会跳过，未在途的补齐）
            const m = Object.assign({}, _thumbCache)
            for (let j = 0; j < missing.length; ++j) m[missing[j]] = null
            _thumbCache = m
            console.log("[THUMB] request", missing.length, "token", token)
            YuvBridge.requestYuvFileThumbs(missing, 320, token)
        }
        Connections {
            target: YuvBridge
            function onYuvFileThumbReady(path, pngBase64) {
                const m = Object.assign({}, yuvSetupView._thumbCache)
                if (pngBase64 && pngBase64.length > 0)
                    m[path] = pngBase64          // PNG Base64，显示处用 Image 元素加载
                else if (m[path] !== undefined)
                    m[path] = "failed"           // 解码失败 → 占位图标
                yuvSetupView._thumbCache = m
                console.log("[THUMB] ready", path.split("/").pop(), pngBase64 && pngBase64.length > 0 ? "OK(" + pngBase64.length + ")" : "FAILED")
            }
        }

        // ── 右键菜单 ──
        property var _ctxPaths: []
        function _rightClickFile(path, ma, mx, my) {
            // 右键的文件不在选区里：按单文件处理；在选区里：作用于整个选区
            const sel = _selectedFiles
            _ctxPaths = sel[path] ? _selectedPaths() : [path]
            const gp = ma.mapToItem(yuvSetupView, mx, my)
            fileCtxMenu.x = Math.min(gp.x, yuvSetupView.width - fileCtxMenu.width - 8)
            fileCtxMenu.y = Math.min(gp.y + 4, yuvSetupView.height - fileCtxMenu.height - 8)
            fileCtxMenu.open()
        }
        function _copyPathsToClipboard(paths) {
            clipHelper.text = paths.join("\n")
            clipHelper.selectAll()
            clipHelper.copy()
            clipHelper.deselect()
            clipHelper.text = ""
        }
        TextEdit { id: clipHelper; visible: false; width: 0; height: 0 }

        // ── 框选（橡皮筋）：把矩形映射回 sortedFileList 的展示次序 ──
        function _bandPaths(isGrid, x, y, w, h) {
            const list = sortedFileList
            const out = []
            const vx = w >= 0 ? x : x + w, vw = Math.abs(w)
            const vy = h >= 0 ? y : y + h, vh = Math.abs(h)
            for (let i = 0; i < list.length; ++i) {
                let ix, iy, iw, ih
                if (isGrid) {
                    // 按卡片真实矩形判断：卡片位于单元格左上角，宽高各比单元格小 8，
                    // 右侧和下方是缝隙。坐标与框选层一致（均为网格视图坐标系）。
                    const cw = yuvFileGridView.cellWidth, ch = yuvFileGridView.cellHeight
                    iw = cw - 8; ih = ch - 8
                    ix = (i % yuvFileGridView.columns) * cw
                    iy = Math.floor(i / yuvFileGridView.columns) * ch
                    iy -= yuvFileGridView.contentY
                } else {
                    iw = yuvFileListView.width; ih = 38
                    ix = 0
                    iy = i * (ih + 2)
                    iy -= yuvFileListView.contentY
                }
                if (vx < ix + iw && ix < vx + vw && vy < iy + ih && iy < vy + vh) out.push(list[i])
            }
            return out
        }
        function _setSelectedFromBand(paths) {
            const m = {}
            for (let i = 0; i < paths.length; ++i) m[paths[i]] = true
            _selectedFiles = m
            _selectAllChecked = _isAllSelected()
        }
        // 当前正在编辑参数的文件（用于切换时保存旧参数、加载新参数）
        property string currentPath: ""
        // 防止初始化时空列表覆盖持久化数据
        property bool _loaded: false
        anchors.fill: parent
        visible: YuvBridge.slotCount === 0

        // 点击任意非交互区域取消选中：z=-1 置于所有卡片/按钮/文件行之下，
        // 空白点击才穿透到这里；Flickable 的 ListView 另用 indexAt 精确判断。
        MouseArea {
            z: -1
            anchors.fill: parent
            onClicked: yuvSetupView._clearSelection()
        }

        // ── 文件列表持久化：加载/保存 ──
        Component.onCompleted: {
            const saved = YuvBridge.yuvFileList()
            console.log("[yuvSetupView] Component.onCompleted loaded:", saved.length, "files")
            if (saved && saved.length > 0) {
                // 剔除磁盘上已不存在的残留条目，并回写持久化以清理死数据
                const arr = []
                const missing = []
                for (let i = 0; i < saved.length; ++i) {
                    if (YuvBridge.fileExists(saved[i])) arr.push(saved[i])
                    else missing.push(saved[i])
                }
                if (missing.length > 0) {
                    console.log("[yuvSetupView] dropped missing files:", missing.length)
                    YuvBridge.setYuvFileList(arr)
                }
                if (arr.length > 0) {
                    fileList = arr
                    // 自动选中第一个文件
                    selectedIndex = 0
                    var s = {}
                    s[arr[0]] = true
                    _selectedFiles = s
                    _anchorIndex = 0
                    _selectAllChecked = false
                }
                _batchLoadFileInfo()
            }
            _loaded = true
            // 启动恢复的列表不触发 onFileListChanged（_loaded 守卫），
            // 这里补一次缩略图批量请求
            _requestAllThumbs()
        }

        onFileListChanged: {
            if (!_loaded) return  // 初始化阶段不写入，防止清空持久化
            console.log("[yuvSetupView] fileList changed:", fileList.length, "items")
            YuvBridge.setYuvFileList(fileList)
            // 同步清理选中集：删除已不在列表中的路径
            var seen = new Set()
            for (var i = 0; i < fileList.length; ++i) seen.add(fileList[i])
            var newSel = {}
            var changed = false
            for (var key in _selectedFiles) {
                if (seen.has(key)) {
                    newSel[key] = true
                } else {
                    changed = true
                }
            }
            if (changed) {
                _selectedFiles = newSel
                _selectAllChecked = _isAllSelected()
            }
            // 批量加载新文件的文件大小/修改时间
            _batchLoadFileInfo()
            // 网格缩略图：重建缓存代际（作废在途结果）并异步批量生成
            _thumbCache = {}
            _requestAllThumbs()
        }

        // ── 参数联动：切换文件时保存旧参数、加载新参数 ──
        onSelectedIndexChanged: {
            // 1) 保存旧文件参数（如果正在编辑某个文件）
            if (currentPath !== "" && yuvSetupW && yuvSetupH) {
                saveCurrentParams()
            }
            // 2) 更新当前文件
            if (selectedIndex >= 0 && selectedIndex < fileList.length) {
                currentPath = fileList[selectedIndex]
            } else {
                currentPath = ""
            }
            // 3) 加载新文件参数（无记录则回默认）
            loadParamsForCurrent()
        }

        function currentFmt() {
            let baseFmt = "yuv420p"
            if (yuvFmtCombo && yuvFmtCombo.model && yuvFmtCombo.currentIndex >= 0
                    && yuvFmtCombo.currentIndex < yuvFmtCombo.model.length) {
                baseFmt = yuvFmtCombo.model[yuvFmtCombo.currentIndex].fmt
            }
            // 根据 bit depth 组合最终格式名
            // 例如 yuv420p + 10bit → yuv420p10le
            const bd = currentBitDepth()
            if (bd === 10) {
                // 如果 baseFmt 已经含 "10"，不重复加
                if (baseFmt.indexOf("10") < 0) {
                    return baseFmt + "10le"
                }
            }
            return baseFmt
        }

        function currentBitDepth() {
            if (yuvBitDepthCombo && yuvBitDepthCombo.model && yuvBitDepthCombo.currentIndex >= 0
                    && yuvBitDepthCombo.currentIndex < yuvBitDepthCombo.model.length) {
                return yuvBitDepthCombo.model[yuvBitDepthCombo.currentIndex].value
            }
            return 8
        }

        function saveCurrentParams() {
            if (currentPath === "") return
            const w   = parseInt(yuvSetupW.text) || 1920
            const h   = parseInt(yuvSetupH.text) || 1080
            const fmt = currentFmt()
            const fps = parseFloat(yuvFpsCombo.displayText) || 30.0
            const bd  = currentBitDepth()
            YuvBridge.setYuvFileParams(currentPath, w + "x" + h + "|" + fmt + "|" + fps + "|" + bd)
            // 参数变了：作废旧缩略图，按新参数重新生成
            invalidateThumb(currentPath)
        }

        // 作废单文件缩略图并重新请求（参数保存后调用）
        function invalidateThumb(path) {
            if (!(path in _thumbCache)) return
            const m = Object.assign({}, _thumbCache)
            delete m[path]
            _thumbCache = m
            _requestAllThumbs()
        }

        function resolveExportJob(path) {
            if (path === currentPath)
                saveCurrentParams()
            let w = 1920, h = 1080, fmt = "yuv420p", fps = 30.0
            const stored = YuvBridge.yuvFileParams(path)
            if (stored && stored.length > 0) {
                const parts = stored.split('|')
                if (parts.length >= 1) {
                    const wh = parts[0].split('x')
                    if (wh.length === 2) {
                        w = parseInt(wh[0]) || 1920
                        h = parseInt(wh[1]) || 1080
                    }
                }
                if (parts.length >= 2 && parts[1].length > 0)
                    fmt = parts[1]
                if (parts.length >= 3)
                    fps = parseFloat(parts[2]) || 30.0
            } else {
                const parsed = parseFilenameParams(path)
                if (parsed.width > 0) w = parsed.width
                if (parsed.height > 0) h = parsed.height
                if (parsed.fps > 0) fps = parsed.fps
                if (parsed.is10bit && fmt.indexOf("10") < 0)
                    fmt = fmt + "10le"
                YuvBridge.setYuvFileParams(path, w + "x" + h + "|" + fmt + "|" + fps + "|" + (parsed.is10bit ? 10 : 8))
            }
            return { path: path, width: w, height: h, format: fmt, fps: fps }
        }

        function buildExportJobs() {
            const paths = _selectedPaths()
            const jobs = []
            for (let i = 0; i < paths.length; ++i)
                jobs.push(resolveExportJob(paths[i]))
            return jobs
        }

        function applyBatchExportRange() {
            const a = Math.max(1, parseInt(batchExportFirstField.text) || 1)
            const lastTxt = batchExportLastField.text ? batchExportLastField.text.trim() : ""
            const b = lastTxt.length === 0 ? 0 : Math.max(1, parseInt(lastTxt) || 0)
            const g = Math.max(1, Math.min(4096, parseInt(batchExportGopField.text) || 32))
            batchExportFirstUi = a
            batchExportLastUi = b
            batchExportGopSize = g
            batchExportFirstField.text = String(a)
            if (b > 0) batchExportLastField.text = String(b)
            return { a: a, b: b, g: g }
        }

        // ── 从文件名自动解析参数（宽高、帧率、bit 深度）──
        // 算法：按下划线 split，逐段查找 "数字x数字" 确定宽高，
        //       宽高段紧后的段作为帧率，含 "10bit" 段则标记 10bit。
        // 典型文件名模式：
        //   BQSquare_416x240_60.yuv        → 416×240, 60fps, 8bit
        //   10bit_3_4096x2160_24_f300.yuv  → 4096×2160, 24fps, 10bit
        //   10bit_animation_3400x1912_25.yuv → 3400×1912, 25fps, 10bit
        function parseFilenameParams(filePath) {
            const name = fileBasename(filePath)
            let result = { width: 0, height: 0, fps: 0, is10bit: false }

            // 去掉扩展名后按下划线 split
            const baseName = name.replace(/\.[^.]+$/, "")
            const parts = baseName.split('_')

            let whIdx = -1
            for (let i = 0; i < parts.length; ++i) {
                // 检测 10bit
                if (/^10bit$/i.test(parts[i])) {
                    result.is10bit = true
                    continue
                }
                // 检测宽高：数字x数字（不区分大小写，支持 4096x2160 / 4096X2160）
                const m = parts[i].match(/^(\d+)[xX](\d+)$/)
                if (m && whIdx < 0) {
                    const w = parseInt(m[1])
                    const h = parseInt(m[2])
                    if (w >= 16 && w <= 16384 && h >= 16 && h <= 16384) {
                        result.width = w
                        result.height = h
                        whIdx = i
                    }
                }
            }

            // 帧率：宽高段之后紧跟的段（纯数字或浮点数）
            if (whIdx >= 0 && whIdx + 1 < parts.length) {
                const fpsStr = parts[whIdx + 1]
                const f = parseFloat(fpsStr)
                if (!isNaN(f) && f >= 1 && f <= 240) {
                    result.fps = f
                }
            }

            return result
        }

        function loadParamsForCurrent() {
            if (currentPath === "") return
            const params = YuvBridge.yuvFileParams(currentPath)
            if (params && params.length > 0) {
                // 解析 "1920x1080|yuv420p|30|8" 或旧格式 "1920x1080|yuv420p|30"
                const parts = params.split('|')
                const wh = parts[0].split('x')
                if (wh.length === 2) {
                    yuvSetupW.text = wh[0]
                    yuvSetupH.text = wh[1]
                }
                if (parts.length >= 2) {
                    // 格式可能存储的是 yuv420p10le 这种合成格式，
                    // 需拆回 baseFmt + bitDepth
                    let fmtStr = parts[1]
                    let loadedBd = 8
                    if (fmtStr.indexOf("10le") >= 0) {
                        loadedBd = 10
                        fmtStr = fmtStr.replace("10le", "")
                    }
                    // 在格式列表中匹配 baseFmt（model 尚未初始化时跳过）
                    for (let i = 0; yuvFmtCombo.model && i < yuvFmtCombo.model.length; ++i) {
                        if (yuvFmtCombo.model[i].fmt === fmtStr) {
                            yuvFmtCombo.currentIndex = i
                            break
                        }
                    }
                    // 设置 bitDepth 下拉
                    yuvBitDepthCombo.currentIndex = (loadedBd === 10) ? 1 : 0
                }
                if (parts.length >= 3) {
                    const f = parseFloat(parts[2]) || 30.0
                    for (let i = 0; yuvFpsCombo.model && i < yuvFpsCombo.model.length; ++i) {
                        if (Math.abs(yuvFpsCombo.model[i].value - f) < 0.01) {
                            yuvFpsCombo.currentIndex = i
                            break
                        }
                    }
                }
                if (parts.length >= 4) {
                    const bd = parseInt(parts[3]) || 8
                    yuvBitDepthCombo.currentIndex = (bd === 10) ? 1 : 0
                }
                // 同步尺寸预设下拉选中
                yuvSizeCombo.rebuild()
            } else {
                // 新文件：尝试从文件名解析参数
                const parsed = parseFilenameParams(currentPath)

                // 宽高：解析到则填入，否则保留空（不乱填）
                if (parsed.width > 0 && parsed.height > 0) {
                    yuvSetupW.text = String(parsed.width)
                    yuvSetupH.text = String(parsed.height)
                } else {
                    yuvSetupW.text = ""
                    yuvSetupH.text = ""
                }

                // 像素格式：默认 yuv420p（bitDepth 单独控制 8/10bit）
                for (let i = 0; i < yuvFmtCombo.model.length; ++i) {
                    if (yuvFmtCombo.model[i].fmt === "yuv420p") { yuvFmtCombo.currentIndex = i; break }
                }

                // bit 位宽
                yuvBitDepthCombo.currentIndex = parsed.is10bit ? 1 : 0

                // 帧率：解析到则选中最接近的，否则选默认 30fps
                if (parsed.fps > 0) {
                    let bestIdx = -1, bestDiff = 9999
                    for (let i = 0; i < yuvFpsCombo.model.length; ++i) {
                        const diff = Math.abs(yuvFpsCombo.model[i].value - parsed.fps)
                        if (diff < bestDiff) { bestDiff = diff; bestIdx = i }
                    }
                    if (bestIdx >= 0 && bestDiff < 1) {
                        yuvFpsCombo.currentIndex = bestIdx
                    } else {
                        for (let i = 0; i < yuvFpsCombo.model.length; ++i) {
                            if (yuvFpsCombo.model[i].value === 30) { yuvFpsCombo.currentIndex = i; break }
                        }
                    }
                } else {
                    for (let i = 0; i < yuvFpsCombo.model.length; ++i) {
                        if (yuvFpsCombo.model[i].value === 30) { yuvFpsCombo.currentIndex = i; break }
                    }
                }

                yuvSizeCombo.rebuild()
            }
        }

        Rectangle {
            anchors.fill: parent
            color: "#101012"
        }

        // ════ 左侧列表 + 右侧参数栏（始终显示；空列表时显示添加提示）══════
        RowLayout {
            anchors.fill: parent
            anchors.margins: 22
            spacing: 18

            // ── 左侧文件列表 ──
            Rectangle {
                Layout.fillWidth: true
                Layout.fillHeight: true
                radius: 10
                color: "#18181e"
                border.color: "#2c2c34"; border.width: 1

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 0
                    anchors.leftMargin: 12
                    anchors.rightMargin: 8
                    anchors.topMargin: 8
                    anchors.bottomMargin: 8
                    spacing: 0

                    // ── 卡片头部操作栏：左侧（开始渲染）| 右侧（排序+添加+文件夹+清空） ──
                    RowLayout {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 36
                        spacing: 8

                        // 左侧：开始渲染 + 批量导出
                        Rectangle {
                            width: 100; height: 28; radius: 6
                            color: yuvRenderHeadMa.containsMouse ? "#3d7adf" : "#2a5fc0"
                            Text {
                                anchors.centerIn: parent
                                text: "开始渲染"
                                color: "#fff"; font.pixelSize: 12; font.bold: true
                            }
                            MouseArea {
                                id: yuvRenderHeadMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    var selPaths = yuvSetupView._selectedPaths()
                                    if (selPaths.length === 0) {
                                        yuvSetupStatus.text = "请先选择要渲染的文件（最多 9 个）"
                                        return
                                    }
                                    if (selPaths.length > 9) {
                                        yuvSetupStatus.text = "最多同时渲染 9 个 YUV，当前选了 " + selPaths.length + " 个"
                                        return
                                    }
                                    yuvSetupView.saveCurrentParams()
                                    const opened = YuvBridge.openFiles(selPaths)
                                    if (opened > 0) {
                                        yuvSetupStatus.text = ""
                                    } else {
                                        yuvSetupStatus.text = "打开失败，请检查路径和参数"
                                    }
                                }
                            }
                        }
                        // 已选计数
                        Text {
                            visible: yuvSetupView._selectedCount() > 0
                            text: "已选 " + yuvSetupView._selectedCount() + " 个"
                            color: "#6a6f76"; font.pixelSize: 11
                        }

                        // 顶部中间提示：按住 Ctrl / Shift 可多选（显眼黄色高亮）
                        Item {
                            Layout.fillWidth: true
                            Text {
                                anchors.centerIn: parent
                                visible: yuvSetupView.fileList.length > 0
                                text: "按住 Ctrl / Shift 可选择多个文件"
                                color: "#f0b429"
                                font.pixelSize: 13
                                font.bold: true
                            }
                        }

                        // 右侧：排序 + 添加 + 文件夹 + 清空（使用 StreamFlatButton 对齐码流分析风格）
                        StreamFlatButton {
                            id: sortBtn
                            text: yuvSetupView.sortLabel + " ▾"
                            enabled: yuvSetupView.fileList.length > 0
                            onClicked: {
                                if (!sortMenu.visible) {
                                    const pt = sortBtn.mapToItem(sortMenuLayer,
                                        sortBtn.width / 2, sortBtn.height)
                                    sortMenu.x = pt.x - sortMenu.width / 2
                                    sortMenu.y = pt.y + 4
                                }
                                sortMenu.visible = !sortMenu.visible
                            }
                        }
                        StreamFlatButton {
                            text: "+ 添加"
                            onClicked: yuvView.openFileDialog()
                        }
                        StreamFlatButton {
                            text: "+ 文件夹"
                            onClicked: yuvView.openFolderDialog()
                        }
                        // 视图切换：网格 / 列表（参考素材库的排列方式）
                        StreamFlatButton {
                            text: yuvSetupView.gridView ? "☰ 列表" : "▦ 网格"
                            enabled: yuvSetupView.fileList.length > 0
                            onClicked: yuvSetupView.gridView = !yuvSetupView.gridView
                        }
                        StreamFlatButton {
                            text: "清空"
                            bgNormal: "#807a2e2e"
                            bgHover:  "#809c3c3c"
                            bgDown:   "#80b84848"
                            textColor: "#f5c6c6"
                            enabled: yuvSetupView.fileList.length > 0
                            onClicked: {
                                yuvSetupView.fileList = []
                                yuvSetupView.selectedIndex = -1
                                yuvSetupView._selectedFiles = ({})
                                yuvSetupView._selectAllChecked = false
                            }
                        }
                    }

                    Rectangle { Layout.fillWidth: true; height: 1; color: "#2c2c34" }

                    // ── 列表区：空时显示提示 + 添加按钮；有文件时显示 ListView ──
                    Item {
                        id: yuvListArea
                        Layout.fillWidth: true; Layout.fillHeight: true

                        // 空状态：居中提示 + 添加按钮
                        ColumnLayout {
                            anchors.centerIn: parent
                            spacing: 14
                            visible: yuvSetupView.fileList.length === 0
                            Canvas {
                                Layout.alignment: Qt.AlignHCenter
                                width: 40; height: 40
                                onPaint: {
                                    var ctx = getContext("2d")
                                    ctx.reset()
                                    ctx.lineWidth = 1.8
                                    ctx.strokeStyle = "#5a5a68"
                                    ctx.fillStyle = "#2a2a34"
                                    ctx.lineJoin = "round"
                                    // 文件夹主体
                                    ctx.beginPath()
                                    ctx.moveTo(4, 12)
                                    ctx.lineTo(4, 34)
                                    ctx.lineTo(36, 34)
                                    ctx.lineTo(36, 12)
                                    ctx.lineTo(22, 12)
                                    ctx.lineTo(19, 8)
                                    ctx.lineTo(4, 8)
                                    ctx.closePath()
                                    ctx.fill()
                                    ctx.stroke()
                                    // 文件夹翻盖
                                    ctx.beginPath()
                                    ctx.moveTo(4, 16)
                                    ctx.lineTo(36, 16)
                                    ctx.stroke()
                                }
                            }
                            Text {
                                Layout.alignment: Qt.AlignHCenter
                                text: "列表为空"
                                color: "#9aa0a6"; font.pixelSize: 13
                            }
                            Text {
                                Layout.alignment: Qt.AlignHCenter
                                text: "点击下方按钮添加文件或文件夹"
                                color: "#6a6a78"; font.pixelSize: 11
                            }
                            RowLayout {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.topMargin: 4
                                spacing: 10
                                Rectangle {
                                    Layout.preferredWidth: 120; Layout.preferredHeight: 32
                                    radius: 6
                                    color: yuvEmptyFileMa.containsMouse ? "#2a2a34" : "#1e1e24"
                                    border.color: yuvEmptyFileMa.containsMouse ? "#4a4a56" : "#3a3a44"
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: "+ 添加文件"; color: "#e8e8ec"; font.pixelSize: 12
                                    }
                                    MouseArea {
                                        id: yuvEmptyFileMa
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: yuvView.openFileDialog()
                                    }
                                }
                                Rectangle {
                                    Layout.preferredWidth: 120; Layout.preferredHeight: 32
                                    radius: 6
                                    color: yuvEmptyFolderMa.containsMouse ? "#2a2a34" : "#1e1e24"
                                    border.color: yuvEmptyFolderMa.containsMouse ? "#4a4a56" : "#3a3a44"
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: "+ 文件夹"; color: "#e8e8ec"; font.pixelSize: 12
                                    }
                                    MouseArea {
                                        id: yuvEmptyFolderMa
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: yuvView.openFolderDialog()
                                    }
                                }
                            }
                        }

                        // 有文件时：列表视图 / 网格视图（右上角按钮切换，参考素材库）。
                        // 两种视图的 model 都走 sortedFileList，按 sortMode 实时排序；
                        // delegate 内通过 modelData 反查 fileList 中的真实索引，
                        // 保证 selectedIndex / 删除等操作始终指向源数组的正确位置。
                        ListView {
                            id: yuvFileListView
                            anchors.fill: parent
                            anchors.margins: 4
                            visible: yuvSetupView.fileList.length > 0 && !yuvSetupView.gridView
                            clip: true; spacing: 2
                            model: visible ? yuvSetupView.sortedFileList : 0

                            // ListView 是 Flickable，空白区点击会被 viewport 吃掉；
                            // 用 z 高于 delegate 的判断层，indexAt 落在行内则穿透给
                            // rowMa（保持选中/多选），行外空白交给框选层。
                            MouseArea {
                                z: 10
                                width: yuvFileListView.width
                                height: yuvFileListView.height
                                y: yuvFileListView.contentY
                                propagateComposedEvents: true
                                onClicked: function(mouse) {
                                    const i = yuvFileListView.indexAt(mouse.x, mouse.y)
                                    if (i >= 0) { mouse.accepted = false; return }
                                    yuvSetupView._clearSelection()
                                }
                            }
                            delegate: Rectangle {
                                required property string modelData
                                required property int index
                                readonly property int srcIndex: yuvSetupView._indexInFileList(modelData)
                                width: ListView.view.width; height: 36
                                radius: 3
                                color: yuvSetupView._selectedFiles[modelData]
                                       ? "#2a3a55"
                                       : (fileItemMa.containsMouse ? "#1e1e24" : "transparent")
                                border.color: yuvSetupView._selectedFiles[modelData] ? "#3a78c8" : "transparent"
                                border.width: 1

                                RowLayout {
                                    z: 1
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 10
                                    spacing: 10
                                    Text {
                                        text: String.fromCharCode(0x2460 + index)  // ① ② ③ ...
                                        color: "#9aa0a6"; font.pixelSize: 12
                                        Layout.preferredWidth: 20
                                    }
                                    Text {
                                        text: yuvView.fileBasename(modelData)
                                        color: "#e8e8ec"; font.pixelSize: 13
                                        Layout.fillWidth: true
                                        elide: Text.ElideMiddle
                                    }
                                    Text {
                                        text: yuvView.fileDir(modelData)
                                        color: "#6a6f76"; font.pixelSize: 10
                                        Layout.maximumWidth: 200
                                        elide: Text.ElideLeft
                                    }
                                    Text {
                                        text: {
                                            var info = yuvSetupView._fileInfoCache[modelData]
                                            if (info && info.fileSize > 0)
                                                return yuvView.formatFileSize(info.fileSize)
                                            return "—"
                                        }
                                        color: "#6a6f76"; font.pixelSize: 10
                                        Layout.preferredWidth: 64
                                        horizontalAlignment: Text.AlignRight
                                    }
                                    Text {
                                        text: {
                                            var info = yuvSetupView._fileInfoCache[modelData]
                                            if (info && info.fileModified)
                                                return info.fileModified
                                            return "—"
                                        }
                                        color: "#6a6f76"; font.pixelSize: 10
                                        Layout.preferredWidth: 140
                                    }
                                    // 跳转到所在文件夹按钮
                                    Rectangle {
                                        Layout.preferredWidth: 22; Layout.preferredHeight: 22
                                        radius: 3
                                        color: fileItemRevealMa.containsMouse ? "#803a3a44" : "transparent"
                                        Canvas {
                                            anchors.centerIn: parent
                                            width: 14; height: 14
                                            onPaint: {
                                                var ctx = getContext("2d")
                                                ctx.reset()
                                                ctx.strokeStyle = fileItemRevealMa.containsMouse ? "#e8e8ec" : "#9aa0a6"
                                                ctx.lineWidth = 1.3
                                                ctx.fillStyle = "transparent"
                                                // 文件夹主体
                                                ctx.beginPath()
                                                ctx.moveTo(1, 4)
                                                ctx.lineTo(5, 4)
                                                ctx.lineTo(6.5, 5.5)
                                                ctx.lineTo(13, 5.5)
                                                ctx.lineTo(13, 12)
                                                ctx.lineTo(1, 12)
                                                ctx.closePath()
                                                ctx.stroke()
                                            }
                                        }
                                        MouseArea {
                                            id: fileItemRevealMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: Fs.revealInFileManager(modelData)
                                        }
                                    }
                                    // 删除按钮
                                    Rectangle {
                                        Layout.preferredWidth: 22; Layout.preferredHeight: 22
                                        radius: 3
                                        color: fileItemDelMa.containsMouse ? "#80b84848" : "transparent"
                                        Text {
                                            anchors.centerIn: parent
                                            text: "×"; color: fileItemDelMa.containsMouse ? "#fff" : "#9aa0a6"
                                            font.pixelSize: 14
                                        }
                                        MouseArea {
                                            id: fileItemDelMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                const arr = yuvSetupView.fileList.slice()
                                                if (srcIndex >= 0 && srcIndex < arr.length) arr.splice(srcIndex, 1)
                                                yuvSetupView.fileList = arr
                                                if (yuvSetupView._selectedFiles[modelData]) {
                                                    var s = Object.assign({}, yuvSetupView._selectedFiles)
                                                    delete s[modelData]
                                                    yuvSetupView._selectedFiles = s
                                                    yuvSetupView._selectAllChecked = yuvSetupView._isAllSelected()
                                                }
                                                let newSel = -1
                                                if (srcIndex >= 0 && srcIndex < arr.length) newSel = srcIndex
                                                else if (arr.length > 0) newSel = arr.length - 1
                                                yuvSetupView.selectedIndex = newSel
                                            }
                                        }
                                    }
                                }
                                MouseArea {
                                    id: fileItemMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    onClicked: (mouse) => {
                                        if (mouse.button === Qt.RightButton)
                                            yuvSetupView._rightClickFile(modelData, fileItemMa, mouse.x, mouse.y)
                                        else
                                            yuvSetupView._onFileClicked(srcIndex, mouse.modifiers)
                                    }
                                }
                            }
                        }

                        // ── 网格视图（文件夹式缩略图预览，参考素材库）──
                        GridView {
                            id: yuvFileGridView
                            anchors.fill: parent
                            anchors.margins: 8
                            visible: yuvSetupView.fileList.length > 0 && yuvSetupView.gridView
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            model: visible ? yuvSetupView.sortedFileList : 0
                            readonly property int columns: Math.max(2, Math.round(width / 150))
                            cellWidth: width / columns
                            cellHeight: cellWidth * 0.62 + 44
                            delegate: Rectangle {
                                id: gridCell
                                required property string modelData
                                required property int index
                                readonly property int srcIndex: yuvSetupView._indexInFileList(modelData)
                                readonly property bool selected: !!yuvSetupView._selectedFiles[modelData]
                                readonly property bool hovered: gridCellMa.containsMouse
                                width: yuvFileGridView.cellWidth - 8
                                height: yuvFileGridView.cellHeight - 8
                                radius: 6
                                color: "#1e1e24"
                                border.width: selected ? 2 : 1
                                border.color: selected ? "#3a78c8" : (hovered ? "#3a3a44" : "#2c2c34")

                                property bool failed: false
                                readonly property var thumbEntry: yuvSetupView._thumbCache[modelData]
                                readonly property bool thumbReady: thumbEntry !== undefined
                                                                   && thumbEntry !== null
                                                                   && thumbEntry !== "failed"
                                Rectangle {
                                    id: gridThumb
                                    anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
                                    height: width * 0.62
                                    radius: 6
                                    color: "#141418"
                                    clip: true
                                    // Base64 缩略图（QImage 跨线程到 QML 会丢失，改传 PNG Base64）
                                    Image {
                                        id: thumbB64
                                        anchors.fill: parent
                                        anchors.margins: 2
                                        visible: gridCell.thumbReady
                                        source: gridCell.thumbReady ? "data:image/png;base64," + gridCell.thumbEntry : ""
                                        fillMode: Image.PreserveAspectFit
                                        cache: false
                                        asynchronous: true
                                    }
                                    // 占位：尚未生成缩略图
                                    Text {
                                        anchors.centerIn: parent
                                        visible: !gridCell.thumbReady && !gridCell.failed
                                        text: "YUV"
                                        color: "#5a5a68"; font.pixelSize: 18; font.bold: true
                                    }
                                    // 生成失败（文件不存在 / 参数不符）
                                    Text {
                                        anchors.centerIn: parent
                                        visible: gridCell.failed
                                        text: "无法预览"
                                        color: "#8a5a5a"; font.pixelSize: 11
                                    }
                                }
                                // 缓存里标记为失败哨兵 → 显示"无法预览"
                                onThumbEntryChanged: failed = (thumbEntry === "failed")

                                // 文件名 + 信息
                                ColumnLayout {
                                    anchors.left: parent.left; anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    anchors.margins: 6
                                    spacing: 1
                                    Text {
                                        Layout.fillWidth: true
                                        text: yuvView.fileBasename(gridCell.modelData)
                                        color: gridCell.selected ? "#ffffff" : "#e8e8ec"
                                        font.pixelSize: 11
                                        elide: Text.ElideMiddle
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: {
                                            var info = yuvSetupView._fileInfoCache[gridCell.modelData]
                                            if (info && info.fileSize > 0)
                                                return yuvView.formatFileSize(info.fileSize) + " · " + (info.fileModified || "")
                                            return "—"
                                        }
                                        color: "#6a6f76"; font.pixelSize: 9
                                        elide: Text.ElideRight
                                    }
                                }

                                MouseArea {
                                    id: gridCellMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    onClicked: (mouse) => {
                                        if (mouse.button === Qt.RightButton)
                                            yuvSetupView._rightClickFile(gridCell.modelData, gridCellMa, mouse.x, mouse.y)
                                        else
                                            yuvSetupView._onFileClicked(gridCell.srcIndex, mouse.modifiers)
                                    }
                                }
                            }

                            // 缝隙转发层：盖在可见区域之上，自己不画任何东西。
                            // 按在卡片上时不处理（交给卡片，单击 / 右键照旧）；
                            // 按在卡片之间或四周的缝隙上时接管，并转给外部的框选层。
                            // 没有它时，缝隙里的按下会先被 GridView 当作拖拽滚动接住，
                            // 外面的框选层收不到，所以只能从网格下方的空白开始框选。
                            // 注意：直接写在 Flickable 里的子项会被放进滚动内容区并跟着
                            // 内容滚动，所以这里显式把父级指定为 GridView 本身，让它
                            // 固定在可见区域上；这样它的坐标与可见区域一致。
                            MouseArea {
                                id: gridGapMa
                                parent: yuvFileGridView
                                anchors.fill: parent
                                z: 50
                                acceptedButtons: Qt.LeftButton
                                onPressed: (m) => {
                                    if (gridBandMa._gridPressOnCard(m.x, m.y)) { m.accepted = false; return }
                                    gridBandMa.bandStart(m.x, m.y)
                                }
                                onPositionChanged: (m) => gridBandMa.bandMove(m.x, m.y)
                                onReleased: (m) => gridBandMa.bandEnd()
                                onCanceled: gridBandMa.bandEnd()
                            }
                        }
                    }
                }

                // ── 右键菜单（参考素材库）：打开所在位置 / 复制路径 / 从列表移除 ──
                component YuvMenuItem: MenuItem {
                    id: yuvMenuItem
                    height: 28
                    contentItem: Text {
                        text: yuvMenuItem.text
                        color: yuvMenuItem.enabled ? "#e8e8ec" : "#6a6f76"
                        font.pixelSize: 12
                        leftPadding: 12
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        color: yuvMenuItem.enabled && yuvMenuItem.hovered ? "#2a3a55" : "transparent"
                        radius: 4
                    }
                }
                component YuvMenuSeparator: MenuSeparator {
                    height: 1; topPadding: 4; bottomPadding: 4
                    contentItem: Rectangle { color: "#2c2c34"; implicitHeight: 1 }
                    background: Rectangle { color: "transparent" }
                }
                Menu {
                    id: fileCtxMenu
                    width: 188
                    topPadding: 6; bottomPadding: 6; leftPadding: 4; rightPadding: 4; spacing: 0
                    background: Rectangle {
                        implicitWidth: 188; implicitHeight: 32
                        color: "#fa17171a"; border.color: "#3a3a44"; border.width: 1; radius: 6
                    }
                    readonly property bool single: yuvSetupView._ctxPaths.length === 1
                    YuvMenuItem {
                        text: "导出特征"
                        enabled: yuvSetupView._ctxPaths.length > 0 && !yuvSetupView.batchExporting
                        onTriggered: {
                            yuvSetupView.saveCurrentParams()
                            yuvSetupView.batchExportFirstUi = 1
                            yuvSetupView.batchExportLastUi = 0
                            yuvSetupView.batchExportStatus = ""
                            yuvSetupView.batchExportPath = ""
                            yuvSetupView.batchExportOk = false
                            yuvSetupView.batchExportRatio = 0
                            batchExportFirstField.text = "1"
                            batchExportLastField.text = ""
                            batchExportPopup.open()
                        }
                    }
                    YuvMenuSeparator {}
                    YuvMenuItem {
                        text: "打开文件所在位置"
                        enabled: fileCtxMenu.single
                        onTriggered: Fs.revealInFileManager(yuvSetupView._ctxPaths[0])
                    }
                    YuvMenuItem {
                        text: "复制文件路径"
                        enabled: yuvSetupView._ctxPaths.length > 0
                        onTriggered: yuvSetupView._copyPathsToClipboard(yuvSetupView._ctxPaths)
                    }
                    YuvMenuSeparator {}
                    YuvMenuItem {
                        text: yuvSetupView._ctxPaths.length > 1
                              ? "从列表移除（" + yuvSetupView._ctxPaths.length + " 个文件）" : "从列表移除"
                        enabled: yuvSetupView._ctxPaths.length > 0
                        onTriggered: {
                            const paths = yuvSetupView._ctxPaths.slice()
                            const arr = yuvSetupView.fileList.filter(function(p) { return paths.indexOf(p) < 0 })
                            yuvSetupView.fileList = arr
                            const m = Object.assign({}, yuvSetupView._selectedFiles)
                            for (let i = 0; i < paths.length; ++i) delete m[paths[i]]
                            yuvSetupView._selectedFiles = m
                            yuvSetupView._selectAllChecked = yuvSetupView._isAllSelected()
                            yuvSetupView.selectedIndex = arr.length > 0 ? 0 : -1
                        }
                    }
                }

                // ── 框选（橡皮筋多选）：在空白处按住左键拖出白色边框的灰色半透明选择框 ──
                // 在文件行/卡片上按下时放行给它们（单击选中 / 右键菜单）。
                Timer {
                    id: bandScroll
                    interval: 16; repeat: true
                    property var view: null
                    property var ma: null
                    property real dir: 0
                    onTriggered: {
                        if (!view || !ma || dir === 0) { stop(); return }
                        view.contentY = Math.max(0, Math.min(view.contentY + dir * 12,
                                                 Math.max(0, view.contentHeight - view.height)))
                        ma.applyBand(ma.curX, ma.curY)
                    }
                }
                MouseArea {
                    id: listBandMa
                    // 与网格框选层同理：直接用列表视图映射到本层父级坐标系的
                    // 位置，避免 yuvListArea 坐标基准不同带来的偏移。
                    x: { const _w = yuvFileListView.width, _h = yuvFileListView.height,
                                _lx = yuvListArea.x, _ly = yuvListArea.y
                         return yuvFileListView.mapToItem(parent, 0, 0).x }
                    y: { const _w = yuvFileListView.width, _h = yuvFileListView.height,
                                _lx = yuvListArea.x, _ly = yuvListArea.y
                         return yuvFileListView.mapToItem(parent, 0, 0).y }
                    width: yuvFileListView.width
                    height: yuvFileListView.height
                    enabled: yuvFileListView.visible
                    acceptedButtons: Qt.LeftButton
                    property bool banding: false
                    property real ax: 0
                    property real curX: 0
                    property real curY: 0
                    Rectangle {
                        id: listBand
                        visible: false
                        color: "#33ffffff"; border.color: "#ffffff"; border.width: 1; z: 90
                    }
                    onPressed: (m) => {
                        if (yuvFileListView.indexAt(m.x, m.y + yuvFileListView.contentY) >= 0) { m.accepted = false; return }
                        banding = true
                        ax = 0; curX = m.x; curY = m.y
                        listBand.visible = true
                        listBand.x = 0; listBand.y = m.y; listBand.width = yuvFileListView.width; listBand.height = 0
                        yuvSetupView._setSelectedFromBand([])
                    }
                    onPositionChanged: (m) => {
                        if (!banding) return
                        curX = m.x; curY = m.y
                        applyBand(m.x, m.y)
                        const d = m.y < 20 ? -Math.min(1, (20 - m.y) / 20)
                                           : m.y > height - 20 ? Math.min(1, (m.y - (height - 20)) / 20) : 0
                        bandScroll.view = yuvFileListView; bandScroll.ma = listBandMa; bandScroll.dir = d
                        if (d !== 0 && !bandScroll.running) bandScroll.restart()
                        else if (d === 0 && bandScroll.running) bandScroll.stop()
                    }
                    function applyBand(px, py) {
                        const by = Math.min(curY, py)
                        const bh = Math.abs(py - curY)
                        listBand.y = by; listBand.height = bh
                        yuvSetupView._setSelectedFromBand(yuvSetupView._bandPaths(false, 0, by, yuvFileListView.width, bh))
                    }
                    onReleased: {
                        bandScroll.stop()
                        if (banding && listBand.height < 4) yuvSetupView._clearSelection()
                        banding = false; listBand.visible = false
                    }
                    onCanceled: { bandScroll.stop(); banding = false; listBand.visible = false }
                }
                MouseArea {
                    id: gridBandMa
                    // 框选层坐标必须与网格视图完全重合：yuvListArea 在带边距的
                    // ColumnLayout 里，直接写 yuvListArea.x + 8 会少算 ColumnLayout
                    // 的边距（水平 12、垂直 8），导致画出来的框比实际命中区域偏上，
                    // 选中范围比框多出下面一行。这里直接取网格视图映射到本层父级
                    // 坐标系的位置；额外读取尺寸与 yuvListArea 坐标，让绑定在
                    // 窗口缩放 / 布局变化时重新计算（mapToItem 结果本身不被绑定追踪）。
                    x: { const _w = yuvFileGridView.width, _h = yuvFileGridView.height,
                                _lx = yuvListArea.x, _ly = yuvListArea.y
                         return yuvFileGridView.mapToItem(parent, 0, 0).x }
                    y: { const _w = yuvFileGridView.width, _h = yuvFileGridView.height,
                                _lx = yuvListArea.x, _ly = yuvListArea.y
                         return yuvFileGridView.mapToItem(parent, 0, 0).y }
                    width: yuvFileGridView.width
                    height: yuvFileGridView.height
                    enabled: yuvFileGridView.visible
                    acceptedButtons: Qt.LeftButton
                    property bool banding: false
                    property real ax: 0
                    property real ayC: 0
                    property real curX: 0
                    property real curY: 0
                    Rectangle {
                        id: gridBand
                        visible: false
                        color: "#33ffffff"; border.color: "#ffffff"; border.width: 1; z: 90
                    }
                    // 判断网格坐标 (gx, gy) 是否落在卡片本身上。
                    // GridView.indexAt 按整个单元格判定，而卡片只占单元格左上角
                    //（宽高各比单元格小 8），单元格右侧和下方的缝隙也会返回索引，
                    // 所以要再换算格内偏移确认是否真的按在卡片上。
                    function _gridPressOnCard(gx, gy) {
                        const gv = yuvFileGridView
                        const contentY = gy + gv.contentY
                        const col = Math.floor(gx / gv.cellWidth)
                        const row = Math.floor(contentY / gv.cellHeight)
                        if (col < 0 || col >= gv.columns || row < 0) return false
                        const idx = row * gv.columns + col
                        if (idx >= gv.count) return false
                        const lx = gx - col * gv.cellWidth
                        const ly = contentY - row * gv.cellHeight
                        return lx >= 0 && lx < gv.cellWidth - 8 && ly >= 0 && ly < gv.cellHeight - 8
                    }
                    // 框选三步：开始 / 移动 / 结束。坐标均为 GridView 自身坐标系（不含滚动偏移）。
                    function bandStart(gx, gy) {
                        banding = true
                        ax = gx; ayC = gy + yuvFileGridView.contentY
                        curX = gx; curY = gy
                        gridBand.visible = true
                        gridBand.x = gx; gridBand.y = gy; gridBand.width = 0; gridBand.height = 0
                        yuvSetupView._setSelectedFromBand([])
                    }
                    function bandMove(gx, gy) {
                        if (!banding) return
                        curX = gx; curY = gy
                        applyBand(gx, gy)
                        const d = gy < 20 ? -Math.min(1, (20 - gy) / 20)
                                           : gy > height - 20 ? Math.min(1, (gy - (height - 20)) / 20) : 0
                        bandScroll.view = yuvFileGridView; bandScroll.ma = gridBandMa; bandScroll.dir = d
                        if (d !== 0 && !bandScroll.running) bandScroll.restart()
                        else if (d === 0 && bandScroll.running) bandScroll.stop()
                    }
                    function bandEnd() {
                        bandScroll.stop()
                        if (banding && gridBand.width < 4 && gridBand.height < 4) yuvSetupView._clearSelection()
                        banding = false; gridBand.visible = false
                    }
                    onPressed: (m) => {
                        if (_gridPressOnCard(m.x, m.y)) { m.accepted = false; return }
                        bandStart(m.x, m.y)
                    }
                    onPositionChanged: (m) => bandMove(m.x, m.y)
                    function applyBand(px, py) {
                        const bx = Math.min(ax, px), bw = Math.abs(px - ax)
                        const by = ayC - yuvFileGridView.contentY
                        const byv = Math.min(by, py), bh = Math.abs(py - by)
                        gridBand.x = bx; gridBand.y = byv; gridBand.width = bw; gridBand.height = bh
                        yuvSetupView._setSelectedFromBand(yuvSetupView._bandPaths(true, bx, byv, bw, bh))
                    }
                    onReleased: bandEnd()

                    onCanceled: { bandScroll.stop(); banding = false; gridBand.visible = false }
                }

                // ── 排序下拉浮层 + 点击外部关闭：放在 ColumnLayout 之后、DropArea 之前，
                //    作为卡片顶层节点（与 ListView 同祖父），绘制顺序由 z:30 保证在最上层，
                //    不会被列表 hover 高亮（任何 z:0 的兄弟）遮挡。─────────────
                // 位置：sortTrigger 在 RowLayout 内 sortBtn 内，用 sortTrigger.mapToItem
                //      算其在卡片坐标系的位置；sortMenuLayer 始终 enabled 让绑定稳定。
                Item {
                    id: sortMenuLayer
                    // 显式 width/height 而非 anchors.fill：保证子项 mapToItem 坐标系建立，
                    // 即使父是 Layout-managed Item 也能正确返回坐标。
                    anchors.left: parent.left
                    anchors.top: parent.top
                    width: parent.width
                    height: parent.height

                    // 下拉浮层：相对 sortTrigger 底边居中定位（卡片坐标系）。
                    // x/y 不用声明式绑定（mapToItem 内部读取的祖先几何不会被
                    // QML 绑定依赖追踪到，会导致布局变化后位置卡死不更新），
                    // 而是在 sortMa.onClicked 打开时命令式赋值一次。
                    Rectangle {
                        id: sortMenu
                        visible: false
                        width: 170
                        // 显式高度 = Column 内容高度 + 上下 margin；不用 anchors.fill 让
                        // Column 撑满 parent（那样会与下面这行反向循环绑定，退化成 0 高度，
                        // 只是没裁剪所以文字仍能画出来，背板却消失/错位）。
                        height: sortMenuCol.height + 8
                        x: 0
                        y: 0
                        radius: 6
                        color: "#1a1a22"
                        border.color: "#3a3a44"; border.width: 1
                        z: 30

                        Column {
                            id: sortMenuCol
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.margins: 4
                            spacing: 2
                            Repeater {
                                model: yuvSetupView.sortOptions
                                delegate: Rectangle {
                                    required property var modelData
                                    required property int index
                                    width: parent.width; height: 26; radius: 4
                                    color: (sortItemMa.containsMouse || yuvSetupView.sortMode === index)
                                           ? "#2a3a55" : "transparent"
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: (yuvSetupView.sortMode === index)
                                               ? "#ffffff" : "#c8c8d0"
                                        font.pixelSize: 12
                                        font.bold: yuvSetupView.sortMode === index
                                    }
                                    MouseArea {
                                        id: sortItemMa
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            yuvSetupView.sortMode = index
                                            sortMenu.visible = false
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 点击浮层外关闭：覆盖整张卡片的透明 MouseArea。
                    // sortMenu 自身（z:30）之上的点击由它自己处理；其他区域的点击
                    // 冒泡到这里 → 关闭浮层。propagateComposedEvents 让下方按钮
                    //（添加/清空/列表行等）在浮层打开时仍可点击。
                    // hoverEnabled 在菜单打开时同步开启：拦住下方列表行的 hover
                    // 悬浮事件（不接管就会穿透到 ListView delegate，导致鼠标划过
                    // 下拉菜单时，被遮住的列表行 hover 高亮/删除按钮一闪一闪）。
                    MouseArea {
                        anchors.fill: parent
                        z: 29
                        enabled: sortMenu.visible
                        hoverEnabled: sortMenu.visible
                        propagateComposedEvents: true
                        preventStealing: false
                        onPressed: function(mouse) {
                            // 点在 sortBtn 范围内 → 不关闭，让它自己切换
                            const local = sortBtn.mapFromItem(sortMenuLayer, mouse.x, mouse.y)
                            const inBtn = local.x >= 0 && local.x <= sortBtn.width
                                          && local.y >= 0 && local.y <= sortBtn.height
                            if (!inBtn) sortMenu.visible = false
                        }
                    }
                }

                // ── 拖拽接收：整个列表区域支持拖入文件 / 文件夹 ──
                // 覆盖整个文件列表 Rectangle；散文件按 .yuv/.y4m 过滤，
                // 文件夹用 Fs.scanVideoFolder 递归展开（白名单含 yuv/y4m）。
                DropArea {
                    anchors.fill: parent
                    onEntered: function(drag) {
                        if (!drag.hasUrls) { drag.accepted = false; return }
                        drag.accept(Qt.CopyAction)
                    }
                    onDropped: function(drop) {
                        if (!drop.hasUrls) return
                        const newFiles = []
                        for (let i = 0; i < drop.urls.length; ++i) {
                            const u = drop.urls[i]
                            const s = String(u).toLowerCase()
                            // 文件夹优先：能扫出 .yuv/.y4m 即按文件夹展开
                            let scanned = []
                            try { scanned = Fs.scanVideoFolder(u, true) || [] } catch (e) { scanned = [] }
                            if (scanned.length > 0) {
                                for (let j = 0; j < scanned.length; ++j) newFiles.push(scanned[j])
                            } else if (s.endsWith(".yuv") || s.endsWith(".y4m")) {
                                newFiles.push(yuvView.normalizeFilePath(u))
                            }
                        }
                        if (newFiles.length === 0) return
                        // 新拖入的文件置顶（默认按加入时间倒序：最新在最上面）
                        const fresh = newFiles.filter(function(p) {
                            return yuvSetupView.fileList.indexOf(p) < 0
                        })
                        if (fresh.length === 0) return
                        yuvSetupView.fileList = fresh.concat(yuvSetupView.fileList)
                        yuvSetupView.selectedIndex = 0
                        yuvSetupStatus.text = ""
                    }
                }
            }

            // ── 右侧参数栏（始终显示，无选中文件时显示占位）──
            Rectangle {
                Layout.preferredWidth: 320
                Layout.fillHeight: true
                radius: 10
                color: "#18181e"
                border.color: "#2c2c34"; border.width: 1

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 20
                    spacing: 14

                    Text {
                        visible: yuvSetupView.selectedIndex >= 0
                        text: "参数设置"
                        color: "#e8e8ec"; font.pixelSize: 15; font.bold: true
                    }

                    // 无选中文件时的占位
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        visible: yuvSetupView.selectedIndex < 0
                        ColumnLayout {
                            anchors.centerIn: parent
                            spacing: 12
                            Text {
                                Layout.alignment: Qt.AlignHCenter
                                text: yuvSetupView.fileList.length === 0
                                      ? "请先添加文件"
                                      : "在左侧选择文件后可调整参数"
                                color: "#6a6a78"; font.pixelSize: 13
                            }
                        }
                    }

                    // 选中文件名（仅选中时显示）
                    Rectangle {
                        visible: yuvSetupView.selectedIndex >= 0
                        Layout.fillWidth: true; height: 32; radius: 6
                        color: "#14141a"; border.color: "#3a3a44"; border.width: 1
                        Text {
                            anchors.fill: parent
                            anchors.leftMargin: 10; anchors.rightMargin: 10
                            verticalAlignment: Text.AlignVCenter
                            text: yuvSetupView.selectedIndex >= 0
                                  ? yuvSetupView.fileList[yuvSetupView.selectedIndex]
                                  : ""
                            color: "#e8e8ec"; font.pixelSize: 12
                            elide: Text.ElideMiddle
                        }
                    }

                    // ══════ 尺寸预设下拉（内置 + 用户，可保存/删除）══════
                    ColumnLayout {
                        visible: yuvSetupView.selectedIndex >= 0
                        Layout.fillWidth: true; spacing: 4
                        Text { text: "尺寸预设"; color: "#9aa0a6"; font.pixelSize: 11 }
                        RowLayout {
                            Layout.fillWidth: true; spacing: 6
                            ComboBox {
                                id: yuvSizeCombo
                                Layout.fillWidth: true; Layout.preferredHeight: 34
                                textRole: "label"
                                function rebuild() {
                                    // 内置项已不再含"自定义"占位。找不到匹配时 currentIndex = -1，
                                    // contentItem 会回退显示当前手输的 "宽×高" 字符串。
                                    const builtin = [
                                        {label: "480p (720×480 NTSC)", w: 720,  h: 480,  builtin: true},
                                        {label: "576p (720×576 PAL)",  w: 720,  h: 576,  builtin: true},
                                        {label: "720p (1280×720)",     w: 1280, h: 720,  builtin: true},
                                        {label: "1080p (1920×1080)",   w: 1920, h: 1080, builtin: true},
                                        {label: "4K (3840×2160)",      w: 3840, h: 2160, builtin: true}
                                    ]
                                    const user = []
                                    const ss = YuvBridge.yuvSizePresets()
                                    for (let i = 0; i < ss.length; ++i) {
                                        const p = ss[i].split('x')
                                        user.push({
                                            label: ss[i],
                                            w: parseInt(p[0]) || 0,
                                            h: parseInt(p[1]) || 0,
                                            builtin: false,
                                            key: ss[i]
                                        })
                                    }
                                    model = builtin.concat(user)
                                    // 同步选中：如果手输宽高匹配某项，自动指向它；否则 -1（无匹配）
                                    const cw = parseInt(yuvSetupW.text) || 0
                                    const ch = parseInt(yuvSetupH.text) || 0
                                    let found = -1
                                    for (let i = 0; i < model.length; ++i) {
                                        if (model[i].w === cw && model[i].h === ch) { found = i; break }
                                    }
                                    currentIndex = found
                                }
                                Component.onCompleted: rebuild()
                                Connections {
                                    target: YuvBridge
                                    function onYuvPresetsChanged() { yuvSizeCombo.rebuild() }
                                }
                                onActivated: {
                                    const it = model[currentIndex]
                                    if (it && it.w > 0 && it.h > 0) {
                                        yuvSetupW.text = it.w.toString()
                                        yuvSetupH.text = it.h.toString()
                                    }
                                }
                                background: Rectangle { color: "#14141a"; radius: 6; border.color: "#3a3a44"; border.width: 1 }
                                contentItem: Text {
                                    // 选中时显示下拉项的 label；无匹配（currentIndex = -1）时回退显示
                                    // 当前手输宽高（例如 "1920×1080"），让用户清楚看到当前值。
                                    text: (yuvSizeCombo.currentIndex >= 0 && yuvSizeCombo.model[yuvSizeCombo.currentIndex]
                                          ? yuvSizeCombo.model[yuvSizeCombo.currentIndex].label
                                          : ((parseInt(yuvSetupW.text) || 0) + "×" + (parseInt(yuvSetupH.text) || 0)))
                                    color: "#e8e8ec"; font.pixelSize: 13
                                    verticalAlignment: Text.AlignVCenter
                                    leftPadding: 10
                                }
                                popup: Popup {
                                    id: yuvSizePopup
                                    y: yuvSizeCombo.height; width: yuvSizeCombo.width; padding: 2
                                    background: Rectangle { color: "#14141a"; radius: 6; border.color: "#3a3a44"; border.width: 1 }
                                    contentItem: ListView {
                                        clip: true
                                        implicitHeight: Math.min(contentHeight, 280)
                                        model: yuvSizeCombo.model
                                        delegate: Item {
                                            width: yuvSizeCombo.width; height: 30
                                            required property var modelData
                                            required property int index
                                            Rectangle {
                                                anchors.fill: parent
                                                color: yuvSizeRowMa.containsMouse ? "#2a2a32" : "transparent"
                                            }
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 8; anchors.rightMargin: 4
                                                spacing: 4
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.label
                                                    color: "#e8e8ec"; font.pixelSize: 13
                                                    verticalAlignment: Text.AlignVCenter
                                                }
                                                Rectangle {
                                                    Layout.preferredWidth: 22; Layout.preferredHeight: 22
                                                    radius: 11
                                                    color: yuvSizeDelMa.containsMouse ? "#b85a5a" : "transparent"
                                                    visible: !modelData.builtin
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "×"; color: "#f5a3a3"; font.pixelSize: 14; font.bold: true
                                                    }
                                                }
                                            }
                                            MouseArea {
                                                id: yuvSizeRowMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    yuvSizeCombo.currentIndex = index
                                                    yuvSizeCombo.activated(index)
                                                    yuvSizePopup.close()
                                                }
                                            }
                                            MouseArea {
                                                id: yuvSizeDelMa
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: 28; height: 28
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                visible: !modelData.builtin
                                                propagateComposedEvents: false
                                                onClicked: YuvBridge.removeYuvSizePreset(modelData.key)
                                            }
                                        }
                                    }
                                }
                            }
                            Rectangle {
                                width: 64; height: 34; radius: 6
                                color: yuvSizeSaveMa.containsMouse ? "#2a2a34" : "#1e1e24"
                                border.color: yuvSizeSaveMa.containsMouse ? "#4a4a56" : "#3a3a44"
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "+ 保存"; color: "#cfd2d6"; font.pixelSize: 12
                                }
                                MouseArea {
                                    id: yuvSizeSaveMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const w = parseInt(yuvSetupW.text) || 0
                                        const h = parseInt(yuvSetupH.text) || 0
                                        if (w > 0 && h > 0) {
                                            const key = w + "x" + h
                                            YuvBridge.addYuvSizePreset(key)
                                            yuvSizeCombo.rebuild()
                                            // 保存后下拉指向新建的用户项（user 在 builtin 之后），
                                            // 而不是回到 "自定义"。
                                            for (let i = 0; i < yuvSizeCombo.model.length; ++i) {
                                                if (yuvSizeCombo.model[i].key === key) {
                                                    yuvSizeCombo.currentIndex = i
                                                    break
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 宽 / 高（手输，与预设下拉双向）
                    RowLayout {
                        visible: yuvSetupView.selectedIndex >= 0
                        Layout.fillWidth: true; spacing: 10
                        ColumnLayout {
                            Layout.fillWidth: true; spacing: 4
                            Text { text: "宽"; color: "#9aa0a6"; font.pixelSize: 11 }
                            Rectangle {
                                Layout.fillWidth: true; Layout.preferredHeight: 34; radius: 6
                                color: "#14141a"; border.color: "#3a3a44"; border.width: 1
                                TextInput {
                                    id: yuvSetupW
                                    anchors.fill: parent; anchors.margins: 6
                                    color: "#e8e8ec"; font.pixelSize: 13
                                    text: "1920"
                                    horizontalAlignment: TextInput.AlignHCenter
                                    validator: IntValidator { bottom: 1; top: 16384 }
                                    onTextChanged: yuvSetupView.saveCurrentParams()
                                }
                            }
                        }
                        ColumnLayout {
                            Layout.fillWidth: true; spacing: 4
                            Text { text: "高"; color: "#9aa0a6"; font.pixelSize: 11 }
                            Rectangle {
                                Layout.fillWidth: true; Layout.preferredHeight: 34; radius: 6
                                color: "#14141a"; border.color: "#3a3a44"; border.width: 1
                                TextInput {
                                    id: yuvSetupH
                                    anchors.fill: parent; anchors.margins: 6
                                    color: "#e8e8ec"; font.pixelSize: 13
                                    text: "1080"
                                    horizontalAlignment: TextInput.AlignHCenter
                                    validator: IntValidator { bottom: 1; top: 16384 }
                                    onTextChanged: yuvSetupView.saveCurrentParams()
                                }
                            }
                        }
                    }

                    // ══════ 像素格式下拉（内置 + 用户，可保存/删除）══════
                    ColumnLayout {
                        visible: yuvSetupView.selectedIndex >= 0
                        Layout.fillWidth: true; spacing: 4
                        Text { text: "像素格式"; color: "#9aa0a6"; font.pixelSize: 11 }
                        RowLayout {
                            Layout.fillWidth: true; spacing: 6
                            ComboBox {
                                id: yuvFmtCombo
                                Layout.fillWidth: true; Layout.preferredHeight: 34
                                textRole: "label"
                                function rebuild() {
                                    const builtin = [
                                        {label: "yuv400 (灰度)",       fmt: "yuv400", builtin: true},
                                        {label: "yuv420p (I420)",        fmt: "yuv420p", builtin: true},
                                        {label: "yuv422p (I422)",        fmt: "yuv422p", builtin: true},
                                        {label: "yuv440p",               fmt: "yuv440p", builtin: true},
                                        {label: "yuv444p (I444)",        fmt: "yuv444p", builtin: true},
                                        {label: "yuvj420p (JPEG)",       fmt: "yuvj420p", builtin: true},
                                        {label: "yuvj422p (JPEG)",       fmt: "yuvj422p", builtin: true},
                                        {label: "yuvj444p (JPEG)",       fmt: "yuvj444p", builtin: true},
                                        {label: "nv12 (semi-planar 420)", fmt: "nv12", builtin: true},
                                        {label: "nv21 (semi-planar 420)", fmt: "nv21", builtin: true},
                                        {label: "nv16 (semi-planar 422)", fmt: "nv16", builtin: true},
                                        {label: "nv24 (semi-planar 444)", fmt: "nv24", builtin: true},
                                        {label: "yuyv422 (packed)",      fmt: "yuyv422", builtin: true},
                                        {label: "uyvy422 (packed)",      fmt: "uyvy422", builtin: true}
                                    ]
                                    const user = []
                                    const fs = YuvBridge.yuvFormatPresets()
                                    for (let i = 0; i < fs.length; ++i) {
                                        user.push({label: fs[i], fmt: fs[i], builtin: false, key: fs[i]})
                                    }
                                    model = builtin.concat(user)
                                }
                                Component.onCompleted: {
                                    rebuild()
                                    // 默认选中 yuv420p（I420，最常用）
                                    for (let i = 0; i < model.length; ++i) {
                                        if (model[i].fmt === "yuv420p") { currentIndex = i; break }
                                    }
                                }
                                Connections {
                                    target: YuvBridge
                                    function onYuvPresetsChanged() { yuvFmtCombo.rebuild() }
                                }
                                onActivated: yuvSetupView.saveCurrentParams()
                                background: Rectangle { color: "#14141a"; radius: 6; border.color: "#3a3a44"; border.width: 1 }
                                contentItem: Text {
                                    text: yuvFmtCombo.displayText
                                    color: "#e8e8ec"; font.pixelSize: 13
                                    verticalAlignment: Text.AlignVCenter
                                    leftPadding: 10
                                }
                                popup: Popup {
                                    id: yuvFmtPopup
                                    y: yuvFmtCombo.height; width: yuvFmtCombo.width; padding: 2
                                    background: Rectangle { color: "#14141a"; radius: 6; border.color: "#3a3a44"; border.width: 1 }
                                    contentItem: ListView {
                                        clip: true
                                        implicitHeight: Math.min(contentHeight, 300)
                                        model: yuvFmtCombo.model
                                        delegate: Item {
                                            width: yuvFmtCombo.width; height: 30
                                            required property var modelData
                                            required property int index
                                            Rectangle {
                                                anchors.fill: parent
                                                color: yuvFmtRowMa.containsMouse ? "#2a2a32" : "transparent"
                                            }
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 8; anchors.rightMargin: 4
                                                spacing: 4
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.label
                                                    color: "#e8e8ec"; font.pixelSize: 13
                                                }
                                                Rectangle {
                                                    Layout.preferredWidth: 22; Layout.preferredHeight: 22
                                                    radius: 11
                                                    color: yuvFmtDelMa.containsMouse ? "#b85a5a" : "transparent"
                                                    visible: !modelData.builtin
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "×"; color: "#f5a3a3"; font.pixelSize: 14; font.bold: true
                                                    }
                                                }
                                            }
                                            MouseArea {
                                                id: yuvFmtRowMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    yuvFmtCombo.currentIndex = index
                                                    yuvFmtCombo.activated(index)
                                                    yuvFmtPopup.close()
                                                }
                                            }
                                            MouseArea {
                                                id: yuvFmtDelMa
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: 28; height: 28
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                visible: !modelData.builtin
                                                propagateComposedEvents: false
                                                onClicked: YuvBridge.removeYuvFormatPreset(modelData.key)
                                            }
                                        }
                                    }
                                }
                            }
                            Rectangle {
                                width: 64; height: 34; radius: 6
                                color: yuvFmtSaveMa.containsMouse ? "#2a2a34" : "#1e1e24"
                                border.color: yuvFmtSaveMa.containsMouse ? "#4a4a56" : "#3a3a44"
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "+ 保存"; color: "#cfd2d6"; font.pixelSize: 12
                                }
                                MouseArea {
                                    id: yuvFmtSaveMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (yuvFmtCombo.displayText) {
                                            const key = yuvFmtCombo.displayText.trim().toLowerCase()
                                            if (!key) return
                                            YuvBridge.addYuvFormatPreset(key)
                                            yuvFmtCombo.rebuild()
                                            // 保存后下拉指向新建的用户项
                                            for (let i = 0; i < yuvFmtCombo.model.length; ++i) {
                                                if (yuvFmtCombo.model[i].key === key) {
                                                    yuvFmtCombo.currentIndex = i
                                                    break
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ══════ 帧率下拉（内置 + 用户，可保存/删除）══════
                    ColumnLayout {
                        visible: yuvSetupView.selectedIndex >= 0
                        Layout.fillWidth: true; spacing: 4
                        Text { text: "帧率 (fps)"; color: "#9aa0a6"; font.pixelSize: 11 }
                        RowLayout {
                            Layout.fillWidth: true; spacing: 6
                            ComboBox {
                                id: yuvFpsCombo
                                Layout.fillWidth: true; Layout.preferredHeight: 34
                                textRole: "label"
                                function rebuild() {
                                    const builtin = [
                                        {label: "23.976", value: 23.976, builtin: true},
                                        {label: "24",     value: 24,    builtin: true},
                                        {label: "25",     value: 25,    builtin: true},
                                        {label: "29.97",  value: 29.97, builtin: true},
                                        {label: "30",     value: 30,    builtin: true},
                                        {label: "50",     value: 50,    builtin: true},
                                        {label: "59.94",  value: 59.94, builtin: true},
                                        {label: "60",     value: 60,    builtin: true},
                                        {label: "120",    value: 120,   builtin: true}
                                    ]
                                    const user = []
                                    const fs = YuvBridge.yuvFpsPresets()
                                    for (let i = 0; i < fs.length; ++i) {
                                        user.push({
                                            label: fs[i].toString(),
                                            value: fs[i],
                                            builtin: false,
                                            key: fs[i]
                                        })
                                    }
                                    model = builtin.concat(user)
                                }
                                Component.onCompleted: {
                                    rebuild()
                                    // 默认选中 30 fps（最常用）
                                    for (let i = 0; i < model.length; ++i) {
                                        if (model[i].value === 30) { currentIndex = i; break }
                                    }
                                }
                                Connections {
                                    target: YuvBridge
                                    function onYuvPresetsChanged() { yuvFpsCombo.rebuild() }
                                }
                                onActivated: yuvSetupView.saveCurrentParams()
                                background: Rectangle { color: "#14141a"; radius: 6; border.color: "#3a3a44"; border.width: 1 }
                                contentItem: Text {
                                    text: yuvFpsCombo.displayText
                                    color: "#e8e8ec"; font.pixelSize: 13
                                    verticalAlignment: Text.AlignVCenter
                                    leftPadding: 10
                                }
                                popup: Popup {
                                    id: yuvFpsPopup
                                    y: yuvFpsCombo.height; width: yuvFpsCombo.width; padding: 2
                                    background: Rectangle { color: "#14141a"; radius: 6; border.color: "#3a3a44"; border.width: 1 }
                                    contentItem: ListView {
                                        clip: true
                                        implicitHeight: Math.min(contentHeight, 280)
                                        model: yuvFpsCombo.model
                                        delegate: Item {
                                            width: yuvFpsCombo.width; height: 30
                                            required property var modelData
                                            required property int index
                                            Rectangle {
                                                anchors.fill: parent
                                                color: yuvFpsRowMa.containsMouse ? "#2a2a32" : "transparent"
                                            }
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 8; anchors.rightMargin: 4
                                                spacing: 4
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: modelData.label
                                                    color: "#e8e8ec"; font.pixelSize: 13
                                                }
                                                Rectangle {
                                                    Layout.preferredWidth: 22; Layout.preferredHeight: 22
                                                    radius: 11
                                                    color: yuvFpsDelMa.containsMouse ? "#b85a5a" : "transparent"
                                                    visible: !modelData.builtin
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "×"; color: "#f5a3a3"; font.pixelSize: 14; font.bold: true
                                                    }
                                                }
                                            }
                                            MouseArea {
                                                id: yuvFpsRowMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    yuvFpsCombo.currentIndex = index
                                                    yuvFpsCombo.activated(index)
                                                    yuvFpsPopup.close()
                                                }
                                            }
                                            MouseArea {
                                                id: yuvFpsDelMa
                                                anchors.right: parent.right
                                                anchors.verticalCenter: parent.verticalCenter
                                                width: 28; height: 28
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                visible: !modelData.builtin
                                                propagateComposedEvents: false
                                                onClicked: YuvBridge.removeYuvFpsPreset(modelData.key)
                                            }
                                        }
                                    }
                                }
                            }
                            Rectangle {
                                width: 64; height: 34; radius: 6
                                color: yuvFpsSaveMa.containsMouse ? "#2a2a34" : "#1e1e24"
                                border.color: yuvFpsSaveMa.containsMouse ? "#4a4a56" : "#3a3a44"
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "+ 保存"; color: "#cfd2d6"; font.pixelSize: 12
                                }
                                MouseArea {
                                    id: yuvFpsSaveMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const f = parseFloat(yuvFpsCombo.displayText) || 0
                                        if (f > 0) {
                                            YuvBridge.addYuvFpsPreset(f)
                                            yuvFpsCombo.rebuild()
                                            // 保存后下拉指向新建的用户项（user 在 builtin 之后）
                                            for (let i = 0; i < yuvFpsCombo.model.length; ++i) {
                                                if (yuvFpsCombo.model[i].value === f) {
                                                    yuvFpsCombo.currentIndex = i
                                                    break
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ══════ bit 位宽选择 ══════
                    ColumnLayout {
                        visible: yuvSetupView.selectedIndex >= 0
                        Layout.fillWidth: true; spacing: 4
                        Text { text: "位宽 (bit depth)"; color: "#9aa0a6"; font.pixelSize: 11 }
                        RowLayout {
                            Layout.fillWidth: true; spacing: 6
                            ComboBox {
                                id: yuvBitDepthCombo
                                Layout.fillWidth: true; Layout.preferredHeight: 34
                                textRole: "label"
                                model: [
                                    {label: "8 bit", value: 8},
                                    {label: "10 bit", value: 10}
                                ]
                                Component.onCompleted: currentIndex = 0
                                onActivated: yuvSetupView.saveCurrentParams()
                                background: Rectangle { color: "#14141a"; radius: 6; border.color: "#3a3a44"; border.width: 1 }
                                contentItem: Text {
                                    text: yuvBitDepthCombo.displayText
                                    color: "#e8e8ec"; font.pixelSize: 13
                                    verticalAlignment: Text.AlignVCenter
                                    leftPadding: 10
                                }
                            }
                        }
                    }

                    Item { Layout.fillHeight: true }

                    // 状态提示（渲染操作已移至列表头部按钮）
                    ColumnLayout {
                        visible: yuvSetupView.selectedIndex >= 0
                        Layout.fillWidth: true; spacing: 8
                        Text {
                            id: yuvSetupStatus
                            color: "#f5a3a3"; font.pixelSize: 11
                            text: ""; Layout.fillWidth: true
                            elide: Text.ElideRight; wrapMode: Text.WordWrap
                        }
                    }
                }
            }
        }

        // 文件对话框（多选 .yuv / .y4m，按追加方式合并到现有列表）
        // currentFolder 在 open() 时由外部调用者（_openFileDialog）回填上次值，确保
        // "添加文件"按钮首次按下就能跳回上次选的目录，而不是默认根目录。
        FileDialog {
            id: yuvSetupFileDialog
            title: "选择 YUV 文件"
            fileMode: FileDialog.OpenFiles
            nameFilters: [
                "YUV / Y4M 文件 (*.yuv *.y4m)",
                "所有文件 (*)"
            ]
            onAccepted: {
                const newPaths = []
                for (let i = 0; i < selectedFiles.length; ++i) {
                    newPaths.push(yuvView.normalizeFilePath(selectedFiles[i]))
                }
                if (newPaths.length === 0) return
                // 记住首个文件所在目录，下次打开时自动跳回去
                if (newPaths.length > 0) {
                    const firstPath = String(newPaths[0])
                    const sep = Math.max(firstPath.lastIndexOf("/"), firstPath.lastIndexOf("\\"))
                    if (sep > 0) YuvBridge.setLastOpenedFolder(firstPath.substring(0, sep))
                }
                // 新添加的文件置顶（默认按加入时间倒序：最新在最上面）
                const fresh = newPaths.filter(function(p) {
                    return yuvSetupView.fileList.indexOf(p) < 0
                })
                if (fresh.length === 0) return
                const merged = fresh.concat(yuvSetupView.fileList)
                yuvSetupView.fileList = merged
                // 自动选中置顶后的第一个新文件
                yuvSetupView.selectedIndex = 0
                var s = {}
                s[merged[0]] = true
                yuvSetupView._selectedFiles = s
                yuvSetupView._anchorIndex = 0
                yuvSetupView._selectAllChecked = false
            }
        }

        // 文件夹对话框（扫描 .yuv / .y4m，按追加方式合并到现有列表）
        // 利用 Fs.scanVideoFolderPath 的白名单（含 yuv / y4m）递归扫描。
        // currentFolder 同样在 open() 时回填上次值。
        FolderDialog {
            id: yuvSetupFolderDialog
            title: "选择 YUV 文件夹"
            onAccepted: {
                const folder = yuvView.normalizeFilePath(selectedFolder)
                YuvBridge.setLastOpenedFolder(folder)
                let found = []
                try { found = Fs.scanVideoFolderPath(folder, true) || [] } catch (e) { found = [] }
                if (found.length === 0) {
                    yuvSetupStatus.text = "未在该文件夹中找到 .yuv / .y4m 文件"
                    return
                }
                // 新添加的文件置顶（默认按加入时间倒序：最新在最上面）
                const fresh = found.filter(function(p) {
                    return yuvSetupView.fileList.indexOf(p) < 0
                })
                if (fresh.length === 0) return
                const merged = fresh.concat(yuvSetupView.fileList)
                yuvSetupView.fileList = merged
                // 自动选中置顶后的第一个新文件
                yuvSetupView.selectedIndex = 0
                var s = {}
                s[merged[0]] = true
                yuvSetupView._selectedFiles = s
                yuvSetupView._anchorIndex = 0
                yuvSetupView._selectAllChecked = false
                yuvSetupStatus.text = ""
            }
        }
    }

    // ── 渲染子界面（render） ────────────────────────────────
    // 布局属性由外层 yuvView 单向下推（菜单/快捷键只写外层），
    // 内层 YuvWindow 通过 Binding 声明式接收 —— 不可用 onLoaded 里的
    // 命令式赋值，那会摧毁内层 openSlotCount → YuvBridge.slotCount 的
    // 绑定，导致 Repeater model 冻结在 0 → 画面全黑。
    Loader {
        id: yuvViewLoader
        anchors.fill: parent
        active: YuvBridge.slotCount > 0
        source: "qrc:/yuv/YuvWindow.qml"
        onLoaded: {
            if (item && item.closeRequested) {
                // 渲染子界面的"← 返回"：关闭全部文件，回到 setup（仍处于 YUV tab）
                item.closeRequested.connect(function() {
                    YuvBridge.closeAll()
                })
            }
        }
    }

    // 外层 → 内层：声明式绑定，菜单改外层属性后立即生效，且可重复触发
    Binding {
        target: yuvViewLoader.item
        property: "layoutMode"
        value: yuvView.layoutMode
        when: yuvViewLoader.item !== null
        restoreMode: Binding.RestoreNone
    }
    Binding {
        target: yuvViewLoader.item
        property: "gridColumns"
        value: yuvView.gridColumns
        when: yuvViewLoader.item !== null
        restoreMode: Binding.RestoreNone
    }
    Binding {
        target: yuvViewLoader.item
        property: "carouselIndex"
        value: yuvView.carouselIndex
        when: yuvViewLoader.item !== null
        restoreMode: Binding.RestoreNone
    }

    Connections {
        target: YuvBridge
        enabled: yuvSetupView.visible
        function onStatsExportProgress(message, ratio) {
            yuvSetupView.batchExporting = true
            yuvSetupView.batchExportStatus = message
            yuvSetupView.batchExportRatio = ratio
        }
        function onStatsExportFinished(ok, message, path) {
            yuvSetupView.batchExporting = false
            yuvSetupView.batchExportOk = ok
            yuvSetupView.batchExportStatus = message
            yuvSetupView.batchExportPath = path || ""
        }
    }

    Popup {
        id: batchExportPopup
        parent: Overlay.overlay
        anchors.centerIn: parent
        modal: true
        padding: 0
        closePolicy: yuvSetupView.batchExporting ? Popup.NoAutoClose : (Popup.CloseOnEscape | Popup.CloseOnPressOutside)
        background: Rectangle {
            color: "#16181d"
            radius: 10
            border.color: "#2c3138"
            border.width: 1
        }

        Column {
            width: 368
            spacing: 0

            Item {
                width: parent.width
                height: 44
                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: "批量导出特征"
                    color: "#e8eaed"
                    font.pixelSize: 14
                    font.bold: true
                }
                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    text: {
                        const n = yuvSetupView._selectedCount()
                        const lastTxt = batchExportLastField.text ? batchExportLastField.text.trim() : ""
                        const range = lastTxt.length === 0 ? "每文件全部帧" : ("每文件 " + batchExportFirstField.text + "–" + lastTxt)
                        return n + " 个序列  ·  " + range
                    }
                    color: "#7d848c"
                    font.pixelSize: 11
                }
            }

            Rectangle { width: parent.width; height: 1; color: "#2c3138" }

            Column {
                width: parent.width
                padding: 16
                spacing: 12

                Text {
                    width: parent.width - 32
                    text: "不必开始渲染。按当前右侧参数（或文件名解析）打开每个选中序列，范围对每个文件各自截断。"
                    color: "#6a7078"
                    font.pixelSize: 10
                    wrapMode: Text.WordWrap
                }

                Row {
                    width: parent.width - 32
                    spacing: 16
                    Column {
                        spacing: 6
                        Text { text: "帧范围"; color: "#8b9198"; font.pixelSize: 11 }
                        Row {
                            spacing: 6
                            Rectangle {
                                width: 72; height: 28; radius: 5
                                color: "#0f1114"
                                border.color: "#2c3138"
                                TextField {
                                    id: batchExportFirstField
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    text: "1"
                                    color: "#e8eaed"
                                    font.pixelSize: 12
                                    font.family: "Menlo"
                                    selectByMouse: true
                                    enabled: !yuvSetupView.batchExporting
                                    verticalAlignment: Text.AlignVCenter
                                    background: Item {}
                                    onEditingFinished: yuvSetupView.applyBatchExportRange()
                                }
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "–"
                                color: "#6a7078"
                                font.pixelSize: 12
                            }
                            Rectangle {
                                width: 72; height: 28; radius: 5
                                color: "#0f1114"
                                border.color: "#2c3138"
                                TextField {
                                    id: batchExportLastField
                                    anchors.fill: parent
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    placeholderText: "全部"
                                    placeholderTextColor: "#5a6068"
                                    color: "#e8eaed"
                                    font.pixelSize: 12
                                    font.family: "Menlo"
                                    selectByMouse: true
                                    enabled: !yuvSetupView.batchExporting
                                    verticalAlignment: Text.AlignVCenter
                                    background: Item {}
                                    onEditingFinished: yuvSetupView.applyBatchExportRange()
                                }
                            }
                        }
                    }
                    Column {
                        spacing: 6
                        Text { text: "GOP 大小"; color: "#8b9198"; font.pixelSize: 11 }
                        Rectangle {
                            width: 88; height: 28; radius: 5
                            color: "#0f1114"
                            border.color: "#2c3138"
                            TextField {
                                id: batchExportGopField
                                anchors.fill: parent
                                anchors.leftMargin: 8
                                anchors.rightMargin: 8
                                text: String(yuvSetupView.batchExportGopSize)
                                color: "#e8eaed"
                                font.pixelSize: 12
                                font.family: "Menlo"
                                selectByMouse: true
                                enabled: !yuvSetupView.batchExporting
                                verticalAlignment: Text.AlignVCenter
                                background: Item {}
                                onEditingFinished: yuvSetupView.applyBatchExportRange()
                            }
                        }
                    }
                }

                Column {
                    width: parent.width - 32
                    spacing: 6
                    Text { text: "文件"; color: "#8b9198"; font.pixelSize: 11 }
                    Row {
                        spacing: 6
                        Repeater {
                            model: [{ k: "batchExpGop", t: "GOP 汇总表", s: "一段一行" }]
                            delegate: Rectangle {
                                required property var modelData
                                width: 148; height: 36; radius: 6
                                color: yuvSetupView[modelData.k] ? "#1c2430" : "#121417"
                                border.color: yuvSetupView[modelData.k] ? "#3a6fd8" : "#2c3138"
                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    spacing: 8
                                    Rectangle {
                                        width: 14; height: 14; radius: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: yuvSetupView[modelData.k] ? "#3a6fd8" : "transparent"
                                        border.color: yuvSetupView[modelData.k] ? "#5a8ee8" : "#4a5058"
                                        Text {
                                            anchors.centerIn: parent
                                            text: yuvSetupView[modelData.k] ? "✓" : ""
                                            color: "#fff"
                                            font.pixelSize: 9
                                        }
                                    }
                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        Text { text: modelData.t; color: "#e0e3e7"; font.pixelSize: 12 }
                                        Text { text: modelData.s; color: "#6a7078"; font.pixelSize: 10 }
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    enabled: !yuvSetupView.batchExporting
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: yuvSetupView[modelData.k] = !yuvSetupView[modelData.k]
                                }
                            }
                        }
                        Rectangle {
                            width: 148; height: 36; radius: 6
                            color: "#1c2430"
                            border.color: "#3a6fd8"
                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left
                                anchors.leftMargin: 10
                                Text { text: "逐帧表"; color: "#e0e3e7"; font.pixelSize: 12 }
                                Text { text: "始终写出"; color: "#6a7078"; font.pixelSize: 10 }
                            }
                        }
                    }
                }

                Column {
                    width: parent.width - 32
                    spacing: 6
                    Text { text: "逐帧列"; color: "#8b9198"; font.pixelSize: 11 }
                    Grid {
                        width: parent.width
                        columns: 2
                        columnSpacing: 6
                        rowSpacing: 6
                        Repeater {
                            model: [
                                { k: "batchExpHistSummary", t: "直方摘要", s: "均值 / 方差 / 极值" },
                                { k: "batchExpHistBins", t: "直方桶", s: "Y/U/V 整列" },
                                { k: "batchExpGradient", t: "梯度纹理", s: "四向 · Lap · Ten" },
                                { k: "batchExpFeatures", t: "帧级特征", s: "TI / 限幅 / 块方差" }
                            ]
                            delegate: Rectangle {
                                required property var modelData
                                width: 160; height: 40; radius: 6
                                color: yuvSetupView[modelData.k] ? "#1c2430" : "#121417"
                                border.color: yuvSetupView[modelData.k] ? "#3a6fd8" : "#2c3138"
                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    spacing: 8
                                    Rectangle {
                                        width: 14; height: 14; radius: 3
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: yuvSetupView[modelData.k] ? "#3a6fd8" : "transparent"
                                        border.color: yuvSetupView[modelData.k] ? "#5a8ee8" : "#4a5058"
                                        Text {
                                            anchors.centerIn: parent
                                            text: yuvSetupView[modelData.k] ? "✓" : ""
                                            color: "#fff"
                                            font.pixelSize: 9
                                        }
                                    }
                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        Text { text: modelData.t; color: "#e0e3e7"; font.pixelSize: 12 }
                                        Text { text: modelData.s; color: "#6a7078"; font.pixelSize: 10 }
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    enabled: !yuvSetupView.batchExporting
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: yuvSetupView[modelData.k] = !yuvSetupView[modelData.k]
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                width: parent.width
                height: 1
                color: "#2c3138"
                visible: yuvSetupView.batchExporting || yuvSetupView.batchExportStatus.length > 0
            }
            Column {
                width: parent.width
                visible: yuvSetupView.batchExporting || yuvSetupView.batchExportStatus.length > 0
                padding: 12
                spacing: 8
                Rectangle {
                    width: parent.width - 24
                    height: 3
                    radius: 2
                    color: "#0f1114"
                    visible: yuvSetupView.batchExporting || yuvSetupView.batchExportRatio > 0
                    Rectangle {
                        width: parent.width * Math.max(0, Math.min(1, yuvSetupView.batchExportRatio))
                        height: parent.height
                        radius: 2
                        color: yuvSetupView.batchExportOk && !yuvSetupView.batchExporting ? "#3dcc7a" : "#3a6fd8"
                    }
                }
                Text {
                    width: parent.width - 24
                    visible: yuvSetupView.batchExportStatus.length > 0
                    text: yuvSetupView.batchExportStatus
                    color: yuvSetupView.batchExportOk && !yuvSetupView.batchExporting ? "#6fbf73" : "#9aa0a6"
                    font.pixelSize: 11
                    wrapMode: Text.WordWrap
                }
            }

            Rectangle { width: parent.width; height: 1; color: "#2c3138" }

            Item {
                width: parent.width
                height: 52
                Row {
                    anchors.right: parent.right
                    anchors.rightMargin: 16
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 8
                    Rectangle {
                        width: 64; height: 28; radius: 5
                        color: "#1c1f24"
                        border.color: "#2c3138"
                        visible: !yuvSetupView.batchExporting
                        Text { anchors.centerIn: parent; text: "关闭"; color: "#b0b6bc"; font.pixelSize: 12 }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: batchExportPopup.close()
                        }
                    }
                    Rectangle {
                        width: 108; height: 28; radius: 5
                        color: "#1c2430"
                        border.color: "#3a6fd8"
                        visible: yuvSetupView.batchExportOk && yuvSetupView.batchExportPath.length > 0 && !yuvSetupView.batchExporting
                        Text { anchors.centerIn: parent; text: "打开所在文件夹"; color: "#d8e4ff"; font.pixelSize: 12 }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: Fs.revealInFileManager(yuvSetupView.batchExportPath)
                        }
                    }
                    Rectangle {
                        width: 64; height: 28; radius: 5
                        visible: yuvSetupView.batchExporting
                        color: "#3a2222"
                        border.color: "#b85a5a"
                        Text { anchors.centerIn: parent; text: "停止"; color: "#f5c4c4"; font.pixelSize: 12 }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                yuvSetupView.batchExportStatus = "正在停止…"
                                YuvBridge.stopExportFrameStats()
                            }
                        }
                    }
                    Rectangle {
                        width: 64; height: 28; radius: 5
                        visible: !yuvSetupView.batchExporting
                        color: "#2a3a55"
                        border.color: "#3a6fd8"
                        Text { anchors.centerIn: parent; text: "导出"; color: "#e8eaed"; font.pixelSize: 12 }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                const r = yuvSetupView.applyBatchExportRange()
                                const jobs = yuvSetupView.buildExportJobs()
                                if (jobs.length === 0) {
                                    yuvSetupView.batchExportStatus = "请先选择要导出的文件"
                                    return
                                }
                                yuvSetupView.batchExporting = true
                                yuvSetupView.batchExportOk = false
                                yuvSetupView.batchExportPath = ""
                                yuvSetupView.batchExportRatio = 0
                                yuvSetupView.batchExportStatus = "正在导出 " + jobs.length + " 个序列…"
                                YuvBridge.startExportFrameStatsBatch(jobs, {
                                    histSummary: yuvSetupView.batchExpHistSummary,
                                    histBins: yuvSetupView.batchExpHistBins,
                                    gradient: yuvSetupView.batchExpGradient,
                                    features: yuvSetupView.batchExpFeatures,
                                    gopSummary: yuvSetupView.batchExpGop,
                                    gopSize: r.g,
                                    firstFrame: r.a - 1,
                                    lastFrame: r.b > 0 ? (r.b - 1) : -1
                                })
                            }
                        }
                    }
                }
            }
        }
    }
}
