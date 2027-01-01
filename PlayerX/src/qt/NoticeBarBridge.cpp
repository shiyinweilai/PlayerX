#include "NoticeBarBridge.h"

#if defined(Q_OS_MACOS)
// 由 MacAppearance.mm 提供：显示/隐藏标题栏公告 overlay。
// 声明放在这里，避免把 Obj-C 头文件暴露给纯 C++ 编译单元。
void setTitleBarNoticeVisible(bool visible);
// 由 MacAppearance.mm 提供：同步「导出」按钮的显示与可用状态。
void updateTitleBarEditorButtons(bool shown, bool exportEnabled,
                                 bool panelCollapsed, bool immersive, int iconMode,
                                 bool libraryCollapsed, bool mediaBackShown);
#endif

void NoticeBarBridge::setVisible(bool v) {
#if defined(Q_OS_MACOS)
    setTitleBarNoticeVisible(v);
#else
    // Windows / Linux：公告尚未实现，空操作（QML 侧无需区分平台）。
    (void)v;
#endif
}

void NoticeBarBridge::setEditorButtons(bool shown, bool exportEnabled,
                                       bool panelCollapsed, bool immersive, int iconMode,
                                       bool libraryCollapsed, bool mediaBackShown) {
#if defined(Q_OS_MACOS)
    updateTitleBarEditorButtons(shown, exportEnabled, panelCollapsed, immersive,
                                iconMode, libraryCollapsed, mediaBackShown);
#else
    // Windows / Linux：系统标题栏没有这些原生按钮，由自绘标题栏实现。
    (void)shown; (void)exportEnabled; (void)panelCollapsed; (void)immersive;
    (void)iconMode; (void)libraryCollapsed; (void)mediaBackShown;
#endif
}
