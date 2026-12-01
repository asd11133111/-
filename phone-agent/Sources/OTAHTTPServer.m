#import "OTAHTTPServer.h"
#import "OTARootHelper.h"
#import "OTALicense.h"
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <ifaddrs.h>
#import <unistd.h>
#import <string.h>
#import <stdint.h>

@interface OTAHTTPServer ()
@property (nonatomic, assign) int listenFD;
@property (nonatomic, assign) uint16_t port;
@end

@implementation OTAHTTPServer

- (NSString *)localIP {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return @"127.0.0.1";
    NSString *result = nil;
    for (struct ifaddrs *ifa = interfaces; ifa; ifa = ifa->ifa_next) {
        if (ifa->ifa_addr && ifa->ifa_addr->sa_family == AF_INET &&
            strcmp(ifa->ifa_name, "en0") == 0) {
            struct sockaddr_in *addr = (struct sockaddr_in *)ifa->ifa_addr;
            result = [NSString stringWithUTF8String:inet_ntoa(addr->sin_addr)];
            break;
        }
    }
    freeifaddrs(interfaces);
    return result ?: @"127.0.0.1";
}

- (BOOL)startOnPort:(uint16_t)port error:(NSError **)error {
    self.port = port;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        if (error) *error = [NSError errorWithDomain:@"小旺数码" code:1 userInfo:@{NSLocalizedDescriptionKey:@"socket 创建失败"}];
        return NO;
    }
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = INADDR_ANY;

    if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        if (error) *error = [NSError errorWithDomain:@"小旺数码" code:2 userInfo:@{NSLocalizedDescriptionKey:[NSString stringWithFormat:@"端口 %d 绑定失败", port]}];
        close(fd);
        return NO;
    }
    if (listen(fd, 8) < 0) {
        if (error) *error = [NSError errorWithDomain:@"小旺数码" code:3 userInfo:@{NSLocalizedDescriptionKey:@"listen 失败"}];
        close(fd);
        return NO;
    }
    self.listenFD = fd;

    dispatch_queue_t q = dispatch_queue_create("com.xiaowang.ota.http", DISPATCH_QUEUE_CONCURRENT);
    dispatch_async(q, ^{
        while (1) {
            struct sockaddr_in clientAddr;
            socklen_t len = sizeof(clientAddr);
            int cfd = accept(self.listenFD, (struct sockaddr *)&clientAddr, &len);
            if (cfd < 0) break;
            dispatch_async(q, ^{
                [self handleClient:cfd];
            });
        }
    });
    return YES;
}

- (uint16_t)boundPort { return self.port; }

// 极简 HTTP：读取请求 → 按路径分发 → 返回 200
- (void)handleClient:(int)fd {
    @autoreleasepool {
        NSMutableData *buf = [NSMutableData data];
        char tmp[8192];
        NSString *header = nil;
        NSUInteger contentLength = 0;
        NSUInteger headerEnd = NSNotFound;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];

        while ([deadline timeIntervalSinceNow] > 0) {
            NSString *s = [[NSString alloc] initWithData:buf encoding:NSUTF8StringEncoding];
            NSRange r = [s rangeOfString:@"\r\n\r\n"];
            if (r.location != NSNotFound) {
                header = [s substringToIndex:r.location];
                headerEnd = r.location + 4;
                for (NSString *line in [header componentsSeparatedByString:@"\r\n"]) {
                    if ([[line lowercaseString] hasPrefix:@"content-length:"]) {
                        contentLength = [[[line componentsSeparatedByString:@":"] lastObject] integerValue];
                    }
                }
                break;
            }
            ssize_t n = read(fd, tmp, sizeof(tmp));
            if (n <= 0) break;
            [buf appendBytes:tmp length:n];
        }
        if (!header || headerEnd == NSNotFound) { close(fd); return; }

        NSString *method = @"", *path = @"/";
        NSArray *lines = [header componentsSeparatedByString:@"\r\n"];
        if (lines.count) {
            NSArray *parts = [lines[0] componentsSeparatedByString:@" "];
            if (parts.count > 1) { method = parts[0]; path = parts[1]; }
        }

        while (buf.length < headerEnd + contentLength) {
            ssize_t n = read(fd, tmp, sizeof(tmp));
            if (n <= 0) break;
            [buf appendBytes:tmp length:n];
        }
        NSData *body = [NSData data];
        if (contentLength > 0 && buf.length >= headerEnd + contentLength) {
            body = [buf subdataWithRange:NSMakeRange(headerEnd, contentLength)];
        }

        NSString *response = nil;
        NSString *ctype = @"text/plain; charset=utf-8";

        // 所有写操作都必须先激活：即使从电脑端远程调用也绕不过去
        BOOL isWrite = [method isEqualToString:@"POST"] &&
            ([path isEqualToString:@"/apply"]     || [path isEqualToString:@"/revert"] ||
             [path isEqualToString:@"/supervise"] || [path isEqualToString:@"/unsupervise"] ||
             [path isEqualToString:@"/asup"]      || [path isEqualToString:@"/install"] ||
             [path isEqualToString:@"/remove"]);

        if ((isWrite || [path isEqualToString:@"/delay.mobileconfig"]) && ![OTALicense isActivated]) {
            response = @"未激活：请在手机「小旺数码」App 里输入激活码后再操作。\n"
                        @"获取激活码请联系 库克远房老表 · 微信号 13319551049";
        } else if ([path isEqualToString:@"/license"] && [method isEqualToString:@"GET"]) {
            response = [NSString stringWithFormat:
                @"品牌: 小旺数码\n机器码: %@\n激活状态: %@\n联系方式: %@",
                [OTALicense machineCode],
                [OTALicense isActivated] ? @"已激活" : @"未激活",
                [OTALicense contactText]];
        } else if ([path isEqualToString:@"/status"] && [method isEqualToString:@"GET"]) {
            response = [OTARootHelper statusText];
        } else if ([path isEqualToString:@"/fullstatus"] && [method isEqualToString:@"GET"]) {
            response = [OTARootHelper fullStatusText];
        } else if ([path isEqualToString:@"/apply"] && [method isEqualToString:@"POST"]) {
            BOOL ok = NO;
            response = [OTARootHelper applyAllResult:&ok];
            if (self.onLog) self.onLog(@"一键配置已执行");
        } else if ([path isEqualToString:@"/revert"] && [method isEqualToString:@"POST"]) {
            BOOL ok = NO;
            response = [OTARootHelper revertAllResult:&ok];
            if (self.onLog) self.onLog(@"全部还原已执行");
        } else if ([path isEqualToString:@"/supervise"] && [method isEqualToString:@"POST"]) {
            BOOL ok = NO;
            response = [OTARootHelper enableSupervisionResult:&ok];
        } else if ([path isEqualToString:@"/unsupervise"] && [method isEqualToString:@"POST"]) {
            BOOL ok = NO;
            response = [OTARootHelper disableSupervisionResult:&ok];
        } else if ([path isEqualToString:@"/asup"] && [method isEqualToString:@"POST"]) {
            BOOL ok = NO;
            response = [OTARootHelper installBuiltinASUPResult:&ok];
        } else if ([path isEqualToString:@"/install"] && [method isEqualToString:@"POST"]) {
            if (body.length == 0) {
                response = @"错误：收到空文件";
            } else {
                NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
                NSString *tmpPath = [docs stringByAppendingPathComponent:@"incoming.plist"];
                [body writeToFile:tmpPath atomically:YES];
                if (self.onLog) self.onLog([NSString stringWithFormat:@"收到 plist，%lu 字节", (unsigned long)body.length]);
                BOOL ok = NO;
                NSString *out = [OTARootHelper installPlistAtPath:tmpPath result:&ok];
                response = [NSString stringWithFormat:@"%@\n%@", ok ? @"成功" : @"失败", out];
                if (self.onLog) self.onLog([NSString stringWithFormat:@"安装结果：%@", ok ? @"成功" : @"失败"]);
            }
        } else if ([path isEqualToString:@"/remove"] && [method isEqualToString:@"POST"]) {
            BOOL ok = NO;
            NSString *out = [OTARootHelper removeManagedPlistResult:&ok];
            response = [NSString stringWithFormat:@"%@\n%@", ok ? @"成功" : @"失败", out];
        } else if ([path isEqualToString:@"/delay.mobileconfig"] && [method isEqualToString:@"GET"]) {
            response = [OTARootHelper delayProfileXML];
            ctype = @"application/x-apple-aspen-config";
        } else {
            response = [NSString stringWithFormat:
                @"小旺数码 OTA 助手运行中 · %@\n"
                @"GET  /status | /fullstatus | /license | /delay.mobileconfig\n"
                @"POST /apply | /revert | /supervise | /unsupervise | /asup | /install | /remove\n"
                @"库克远房老表 · 微信号 13319551049",
                [OTALicense isActivated] ? @"已激活" : @"未激活"];
        }

        NSString *full = [NSString stringWithFormat:
            @"HTTP/1.1 200 OK\r\nContent-Type: %@\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n%@",
            ctype, (unsigned long)[response lengthOfBytesUsingEncoding:NSUTF8StringEncoding], response];
        NSData *data = [full dataUsingEncoding:NSUTF8StringEncoding];
        write(fd, data.bytes, data.length);
        close(fd);
    }
}

@end
