// FreeHand-Plugin-Running 插件界面的中文词条（本地增量）：由 i18n.js 通过 [freehand-plugins hook] 合并，
// 不修改官方 i18n.js 的词条内容。说明与合并流程见 FreeHand-Plugin-Running/docs/UPSTREAM.md。
window.freehandPluginsI18n = {
  patterns: [
    [/^Catalog (.+) · (\d+) capabilities$/, "能力目录 $1 · $2 项能力"],
    [/^Approve capabilities for (.+)$/, "确认 $1 需要的能力"],
    [/^Uninstall (.+)\?$/, "卸载 $1？"],
  ],
  phrases: {
    "Plugins": "插件",
    "Capabilities Freehand publishes to plugins. Plugins request them; only Freehand defines them.":
      "Freehand 向插件发布的能力。插件只能声明使用，能力只能由 Freehand 定义。",
    "Plugins are available in the Freehand desktop app.": "插件功能仅在 Freehand 桌面应用可用。",
    "The plugin runtime did not answer.": "插件运行时没有响应。",
    "Interface": "界面", "Configuration": "配置", "Host": "宿主", "Model": "模型",
    "Not yet available": "尚未发布", "Needs approval": "需确认", "Not granted": "未授予",
    "Installed": "已安装", "Install from folder…": "从文件夹安装…", "Installing…": "正在安装…",
    "No plugins installed yet.": "尚未安装任何插件。", "Capabilities": "能力",
    "Active": "已启用", "Enabled": "已启用", "Loaded": "已加载", "Error": "错误", "Install": "安装",
    "Enable": "启用", "Disable": "停用", "Uninstall": "卸载", "Enable plugin": "启用插件",
    "Plugin installed": "插件已安装", "Plugin enabled": "插件已启用", "Plugin disabled": "插件已停用",
    "Plugin uninstalled": "插件已卸载",
    "Its files and granted capabilities are removed. Conversations are not changed.": "将删除插件文件与已授予能力，不会改动对话。",
    "That plugin is already installed.": "该插件已安装。", "That plugin is not installed.": "该插件尚未安装。",
    "Approve every requested capability before enabling.": "启用前请确认每一项所需能力。",
    "This plugin needs capabilities this app does not provide.": "该插件需要此应用未提供的能力。",
    "This plugin needs a different Freehand version.": "该插件需要其他版本的 Freehand。",
    "The folder does not contain a valid plugin manifest.": "该文件夹没有有效的插件清单。",
    "The package checksum does not match its manifest.": "插件包校验和与清单不一致。",
    "Installed files changed since installation. Reinstall the plugin.": "安装文件已被改动，请重新安装该插件。",
    "The plugin runtime did not answer.": "插件运行时没有响应。",
    "Choose a plugin folder to install.": "请选择要安装的插件文件夹。",
    "Permissions": "权限", "Install and manage plugins, and choose what each one may do.": "安装与管理插件，并决定每个插件可以做什么。",
    "What installed plugins may do. Each permission can be switched off, asked about when used, or always allowed.":
      "已安装插件可以做什么。每项权限都可以关闭、使用时提示或总是允许。",
    "A switch applies to every installed plugin that asks for this permission. Open a plugin to choose Off, Ask when used or Always allowed.":
      "开关作用于所有声明该权限的已安装插件。打开插件可为它单独选择关闭、使用时提示或总是允许。",
    "Permission": "权限", "Description": "说明", "Used by": "使用插件", "On": "已允许",
    "Off": "关闭", "Ask when used": "使用时提示", "Always allowed": "总是允许",
    "← Plugins": "← 插件", "Enabled": "已启用", "Plugin is running.": "插件正在运行。",
    "Plugin is not running.": "插件未运行。", "This plugin asks for no permissions.": "该插件没有声明任何权限。",
    "Open plugin details": "打开插件详情", "Allow installed plugins to use this permission": "允许已安装插件使用此权限",
    "Uninstall price-manager?": "卸载价格管理器？", "Reload plugins": "重新加载插件", "Reloading…": "重新加载中…",
    "Plugins reloaded": "插件已重新加载",
    "Billing currency": "计费货币", "Enable custom currency": "启用货币种类自定义",
    "Off: costs use the default $. On: costs are shown in the currency below.": "关闭时全局费用显示为 Freehand 默认的美元 $；开启后按所选货币显示",
    "Default currency": "默认货币",
    "Price tables are read in this currency. Switch the symbol only; no exchange conversion.": "价格表数字按该货币单位解释；只切换符号，不做汇率换算",
    "Currency saved": "计费货币已保存", "Default $ restored": "已恢复默认美元",
    "Reload plugin files from their source folders and restart enabled plugins": "从插件源目录重新载入文件并重载已启用的插件，无需重启应用",
    "由插件提供的设置页面。": "由插件提供的设置页面。", "插件": "插件"
  },
};
