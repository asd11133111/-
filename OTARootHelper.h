#import <Foundation/Foundation.h>

@interface OTARootHelper : NSObject

// 以 root 执行一条 shell 命令，返回 stdout+stderr 合并文本
// 注意：iOS 系统不含 /bin/sh，仅越狱机可用；非越狱机请用下面的结构化接口
+ (NSString *)runRootCommand:(NSString *)command;

// 以 root 杀掉指定守护进程（让系统重新读取配置）
+ (NSString *)killProcess:(NSString *)processName;

// 把指定 plist 安装到受管偏好目录（root:wheel 0644）
+ (NSString *)installPlistAtPath:(NSString *)srcPath result:(BOOL *)success;

// 删除受管偏好 plist
+ (NSString *)removeManagedPlistResult:(BOOL *)success;

// 查询目标文件是否存在及其权限
+ (NSString *)statusText;

// ===== 新增：三合一自动配置 =====
// 开启受监督状态（写 CloudConfigurationDetails.plist）
+ (NSString *)enableSupervisionResult:(BOOL *)success;
// 关闭受监督状态
+ (NSString *)disableSupervisionResult:(BOOL *)success;
// 写入内置的 AlternateSU plist（不再需要电脑推送）
+ (NSString *)installBuiltinASUPResult:(BOOL *)success;
// 一键：开监督 + 写 ASUP + 刷新守护进程
+ (NSString *)applyAllResult:(BOOL *)success;
// 全部还原：关监督 + 删 ASUP + 刷新
+ (NSString *)revertAllResult:(BOOL *)success;
// 完整状态（监督 / ASUP / 目标版本）
+ (NSString *)fullStatusText;
// 内置的 90 天延迟描述文件内容（供 Safari 安装）
+ (NSString *)delayProfileXML;

// ===== root helper 模式入口 =====
// App 被 persona override 以 uid 0 重新拉起时走这里（argv[1] == "--root-helper"）
+ (int)runRootHelperMain:(NSArray *)argv;

@end
