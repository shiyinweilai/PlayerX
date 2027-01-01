#pragma once
#include <QObject>
#include <QString>

// 标题栏公告条的显隐控制桥（供 QML 按当前 tab 切换）。
// 同时也承担「标题栏原生控件状态同步」（如剪辑界面的导出按钮）。
// macOS：公告是叠加在 NSThemeFrame 上的原生 NSView，由 MacAppearance.mm 持有，
//        这里转发 setHidden: 给它。
// 其它平台（含 Windows）：公告尚未实现，本桥为空操作，保证 QML 侧代码统一、
//        将来 Windows 实现后无需改 QML。
class NoticeBarBridge : public QObject {
    Q_OBJECT
public:
    explicit NoticeBarBridge(QObject* parent = nullptr) : QObject(parent) {}

    // QML 调用：true = 显示公告，false = 隐藏。
    Q_INVOKABLE void setVisible(bool v);

    // QML 调用：同步系统标题栏「导出」按钮的状态。
    // shown：当前是否在图片剪辑界面；exportEnabled：时间线上是否有片段（导出是否可用）。
    // iconMode：标题栏图标按钮的显示模式：
    //   0 = 折叠 + 沉浸两个图标都显示（媒体剪辑）；
    //   1 = 只显示折叠图标（YUV 分析，控制右侧统计栏收起/展开）；
    //   2 = 只显示「导出」，不显示图标（播放对比）。
    // macOS：转发给原生标题栏按钮。其它平台没有这个原生按钮，空操作
    //（剪辑页顶栏自己显示返回 / 导出按钮）。
    Q_INVOKABLE void setEditorButtons(bool shown, bool exportEnabled,
                                      bool panelCollapsed = false, bool immersive = false,
                                      int iconMode = 0, bool libraryCollapsed = false,
                                      bool mediaBackShown = false);
};
