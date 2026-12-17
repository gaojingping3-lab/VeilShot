#ifndef VEILSHOT_SMART_REDACTOR_H
#define VEILSHOT_SMART_REDACTOR_H

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

// ============================================================================
// Pure-C CoreGraphics Universal Chat Avatar Detector (v3.0.4)
// Supports high-contrast, smooth sky/minimalist, ultra-pale pastel anime, and
// circular white-bg QQ/WeChat avatars while isolating edge-docked AssistiveTouch.
// ============================================================================

static NSArray<NSDictionary *> *VSDetectChatAvatarsInImage(CGImageRef cgImg, CGSize screenSize) {
    if (!cgImg || screenSize.width < 100.0 || screenSize.height < 100.0) return @[];

    size_t srcW = CGImageGetWidth(cgImg);
    size_t srcH = CGImageGetHeight(cgImg);
    if (srcW < 100 || srcH < 100) return @[];

    int dw = 390;
    int dh = (int)llround((double)dw * (double)srcH / (double)srcW);
    if (dh < 200 || dh > 2000) return @[];

    size_t totalPx = (size_t)dw * (size_t)dh;
    uint8_t *buf = (uint8_t *)calloc(totalPx * 4, 1);
    if (!buf) return @[];

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(
        buf,
        (size_t)dw,
        (size_t)dh,
        8,
        (size_t)dw * 4,
        cs,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big
    );
    CGColorSpaceRelease(cs);
    if (!ctx) {
        free(buf);
        return @[];
    }
    CGContextSetInterpolationQuality(ctx, kCGInterpolationLow);
    CGContextDrawImage(ctx, CGRectMake(0, 0, dw, dh), cgImg);
    CGContextRelease(ctx);

    int yStart = (int)(dh * 0.09);
    int yEnd   = (int)(dh * 0.91);
    if (yEnd <= yStart + 40) {
        free(buf);
        return @[];
    }

    int histR[256] = {0}, histG[256] = {0}, histB[256] = {0};
    int bgCount = 0;
    for (int y = yStart; y < yEnd; y++) {
        for (int s = 0; s < 2; s++) {
            int xs = (s == 0) ? 1 : (dw - 6);
            int xe = (s == 0) ? 5 : (dw - 2);
            for (int x = xs; x < xe; x++) {
                size_t idx = ((size_t)y * (size_t)dw + (size_t)x) * 4;
                histR[buf[idx]]++;
                histG[buf[idx + 1]]++;
                histB[buf[idx + 2]]++;
                bgCount++;
            }
        }
    }
    int bgR = 237, bgG = 237, bgB = 237;
    if (bgCount > 0) {
        int half = bgCount / 2;
        int acc = 0;
        for (int v = 0; v < 256; v++) { acc += histR[v]; if (acc >= half) { bgR = v; break; } }
        acc = 0;
        for (int v = 0; v < 256; v++) { acc += histG[v]; if (acc >= half) { bgG = v; break; } }
        acc = 0;
        for (int v = 0; v < 256; v++) { acc += histB[v]; if (acc >= half) { bgB = v; break; } }
    }

    uint8_t *diff = (uint8_t *)malloc(totalPx);
    uint8_t *edge = (uint8_t *)calloc(totalPx, 1);
    uint8_t *act  = (uint8_t *)malloc(totalPx);
    if (!diff || !edge || !act) {
        free(act); free(edge); free(diff); free(buf);
        return @[];
    }

    for (int y = 0; y < dh; y++) {
        for (int x = 0; x < dw; x++) {
            size_t pIdx = (size_t)y * (size_t)dw + (size_t)x;
            size_t idx = pIdx * 4;
            int r0 = buf[idx], g0 = buf[idx + 1], b0 = buf[idx + 2];

            int dr = abs(r0 - bgR);
            int dg = abs(g0 - bgG);
            int db = abs(b0 - bgB);
            int md = dr > dg ? dr : dg;
            if (db > md) md = db;
            diff[pIdx] = (uint8_t)(md > 255 ? 255 : md);

            int me = 0;
            if (x + 1 < dw) {
                size_t rIdx = idx + 4;
                int ex = abs((int)buf[rIdx] - r0);
                int ey = abs((int)buf[rIdx + 1] - g0);
                int ez = abs((int)buf[rIdx + 2] - b0);
                if (ex > me) me = ex;
                if (ey > me) me = ey;
                if (ez > me) me = ez;
            }
            if (y + 1 < dh) {
                size_t dIdx = ((size_t)(y + 1) * (size_t)dw + (size_t)x) * 4;
                int ex = abs((int)buf[dIdx] - r0);
                int ey = abs((int)buf[dIdx + 1] - g0);
                int ez = abs((int)buf[dIdx + 2] - b0);
                if (ex > me) me = ex;
                if (ey > me) me = ey;
                if (ez > me) me = ez;
            }
            edge[pIdx] = (uint8_t)(me > 255 ? 255 : me);
            act[pIdx]  = (md > 10 || me > 12) ? 1 : 0;
        }
    }

    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    double scaleX = screenSize.width / (double)dw;
    double scaleY = screenSize.height / (double)dh;

    int rowLen = yEnd - yStart;
    uint8_t *rowAct = (uint8_t *)calloc((size_t)rowLen, 1);

    for (int side = 0; side < 2; side++) {
        int lane0 = (side == 0) ? 8 : (dw - 48);
        int lane1 = (side == 0) ? 48 : (dw - 8);
        int ext0  = (side == 0) ? 4 : (dw - 68);
        int ext1  = (side == 0) ? 68 : (dw - 4);
        int extW  = ext1 - ext0;
        if (extW <= 20 || extW > 80) continue;

        for (int r = 0; r < rowLen; r++) {
            int y = yStart + r;
            BOOL edgeDocked = (side == 0)
                ? (diff[(size_t)y * (size_t)dw + 3] > 12 && diff[(size_t)y * (size_t)dw + 4] > 12)
                : (diff[(size_t)y * (size_t)dw + (size_t)(dw - 4)] > 12 && diff[(size_t)y * (size_t)dw + (size_t)(dw - 5)] > 12);
            if (edgeDocked) {
                rowAct[r] = 0;
                continue;
            }
            int cnt = 0;
            for (int x = lane0; x < lane1; x++) {
                cnt += act[(size_t)y * (size_t)dw + (size_t)x];
            }
            rowAct[r] = (cnt >= 6) ? 1 : 0;
        }

        // Safe vertical gap bridging: bridge <= 2 rows ONLY if combined span stays <= 46px
        for (int r = 0; r < rowLen; ) {
            if (rowAct[r]) {
                int s0 = r;
                while (r < rowLen && rowAct[r]) r++;
                int s1 = r;
                int g = s1;
                while (g < rowLen && !rowAct[g] && (g - s1) <= 2) g++;
                if (g < rowLen && rowAct[g] && (g - s1) <= 2) {
                    int t1 = g;
                    while (t1 < rowLen && rowAct[t1]) t1++;
                    if ((t1 - s0) <= 46) {
                        for (int k = s1; k < g; k++) rowAct[k] = 1;
                        r = s0;
                    }
                }
            } else {
                r++;
            }
        }

        BOOL inSeg = NO;
        int segStart = 0;
        for (int r = 0; r <= rowLen; r++) {
            BOOL val = (r < rowLen) ? (rowAct[r] != 0) : NO;
            if (val && !inSeg) {
                inSeg = YES;
                segStart = r;
            } else if (!val && inSeg) {
                inSeg = NO;
                int segH = r - segStart;
                if (segH < 26 || segH > 64) continue;

                int sy0 = yStart + segStart;
                int sy1 = yStart + r;

                uint8_t colAct[80] = {0};
                int firstCol = -1, lastCol = -1;
                int colThresh = (int)(segH * 0.22);
                if (colThresh < 4) colThresh = 4;

                for (int cx = 0; cx < extW; cx++) {
                    int cnt = 0;
                    for (int y = sy0; y < sy1; y++) {
                        cnt += act[(size_t)y * (size_t)dw + (size_t)(ext0 + cx)];
                    }
                    if (cnt >= colThresh) {
                        colAct[cx] = 1;
                        if (firstCol < 0) firstCol = cx;
                        lastCol = cx;
                    }
                }
                if (firstCol < 0) continue;

                int bx0 = 0, bx1 = 0;
                if (side == 0) {
                    bx0 = firstCol;
                    bx1 = bx0;
                    int gap = 0;
                    for (int cx = bx0; cx < extW; cx++) {
                        if (colAct[cx]) {
                            bx1 = cx;
                            gap = 0;
                        } else {
                            gap++;
                            if (gap >= 2) break;
                        }
                    }
                } else {
                    bx1 = lastCol;
                    bx0 = bx1;
                    int gap = 0;
                    for (int cx = bx1; cx >= 0; cx--) {
                        if (colAct[cx]) {
                            bx0 = cx;
                            gap = 0;
                        } else {
                            gap++;
                            if (gap >= 2) break;
                        }
                    }
                }

                int bw = bx1 - bx0 + 1;
                int ax0 = ext0 + bx0;
                int ax1 = ext0 + bx1 + 1;
                int outerDist = (side == 0) ? ax0 : (dw - ax1);
                double aspect = (double)bw / (double)segH;
                if (outerDist < 6 || outerDist > 24 || bw < 28 || bw > 64 || aspect < 0.72 || aspect > 1.50) continue;

                int gx0 = (side == 0) ? (ax1 + 1) : (ax0 - 4);
                int gx1 = (side == 0) ? (ax1 + 4) : (ax0 - 1);
                if (gx0 < 0) gx0 = 0;
                if (gx1 > dw) gx1 = dw;
                if (gx1 > gx0) {
                    int busy = 0, total = 0;
                    for (int y = sy0; y < sy1; y++) {
                        for (int x = gx0; x < gx1; x++) {
                            busy += act[(size_t)y * (size_t)dw + (size_t)x];
                            total++;
                        }
                    }
                    if (total > 0 && ((double)busy / (double)total) > 0.40) continue;
                }

                double sumR = 0, sumG = 0, sumB = 0;
                double sumR2 = 0, sumG2 = 0, sumB2 = 0;
                double satSum = 0;
                int boxPx = 0, fill10Cnt = 0, edge8Cnt = 0;
                double gradSum = 0;
                int gradCnt = 0;

                for (int y = sy0; y < sy1; y++) {
                    for (int x = ax0; x < ax1; x++) {
                        size_t pIdx = (size_t)y * (size_t)dw + (size_t)x;
                        size_t idx = pIdx * 4;
                        double rVal = buf[idx], gVal = buf[idx + 1], bVal = buf[idx + 2];
                        sumR += rVal; sumG += gVal; sumB += bVal;
                        sumR2 += rVal * rVal; sumG2 += gVal * gVal; sumB2 += bVal * bVal;
                        double mx = fmax(rVal, fmax(gVal, bVal));
                        double mn = fmin(rVal, fmin(gVal, bVal));
                        satSum += (mx - mn);
                        if (diff[pIdx] > 10) fill10Cnt++;
                        if (edge[pIdx] > 8)  edge8Cnt++;
                        boxPx++;

                        if (x + 1 < ax1) {
                            size_t rIdx = idx + 4;
                            gradSum += fabs(rVal - buf[rIdx]) + fabs(gVal - buf[rIdx + 1]) + fabs(bVal - buf[rIdx + 2]);
                            gradCnt += 3;
                        }
                        if (y + 1 < sy1) {
                            size_t dIdx = ((size_t)(y + 1) * (size_t)dw + (size_t)x) * 4;
                            gradSum += fabs(rVal - buf[dIdx]) + fabs(gVal - buf[dIdx + 1]) + fabs(bVal - buf[dIdx + 2]);
                            gradCnt += 3;
                        }
                    }
                }
                if (boxPx == 0) continue;

                double fill10 = (double)fill10Cnt / (double)boxPx;
                double edgeD8 = (double)edge8Cnt / (double)boxPx;
                double varR = fmax(0.0, (sumR2 / boxPx) - (sumR / boxPx) * (sumR / boxPx));
                double varG = fmax(0.0, (sumG2 / boxPx) - (sumG / boxPx) * (sumG / boxPx));
                double varB = fmax(0.0, (sumB2 / boxPx) - (sumB / boxPx) * (sumB / boxPx));
                double stdRGB = (sqrt(varR) + sqrt(varG) + sqrt(varB)) / 3.0;
                double sat = satSum / (double)boxPx;
                double grad = (gradCnt > 0) ? (gradSum / (double)gradCnt) : 0.0;

                if (bw < 31 && segH < 31 && sat < 3.0) continue;

                if (fill10 >= 0.38 && edgeD8 >= 0.33 && stdRGB >= 12.0 && grad >= 4.5) {
                    double sideLen = (double)(bw > segH ? bw : segH);
                    double cxMid = (ax0 + ax1) * 0.5;
                    double cyMid = (sy0 + sy1) * 0.5;
                    CGRect rawRect = CGRectMake(
                        (cxMid - sideLen * 0.5) * scaleX,
                        (cyMid - sideLen * 0.5) * scaleY,
                        sideLen * scaleX,
                        sideLen * scaleY
                    );
                    CGRect paddedRect = CGRectInset(rawRect, -2.5, -2.5);
                    [results addObject:@{
                        @"rect": [NSValue valueWithCGRect:paddedRect],
                        @"rawRect": [NSValue valueWithCGRect:rawRect],
                        @"side": @(side),
                        @"label": @"头像已遮挡"
                    }];
                }
            }
        }
    }

    free(rowAct);
    free(act);
    free(edge);
    free(diff);
    free(buf);
    return results;
}

// ============================================================================
// Smart OCR Row-Merging, Full Chinese Address, Name, Chat Nickname & Title
// ============================================================================

@interface VSOCRToken : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) CGRect rect;
@property (nonatomic, strong) id obs;
@property (nonatomic, strong) id cand;
@property (nonatomic, assign) NSRange rowRange;
@end

@implementation VSOCRToken
@end

static BOOL VSIsIgnoredNamePrefix(NSString *s) {
    static NSSet<NSString *> *stop = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        stop = [NSSet setWithArray:@[
            @"电话", @"手机", @"手机号", @"联系电话", @"联系手机", @"联系", @"客服", @"热线",
            @"座机", @"号码", @"收货", @"收货人", @"收件人", @"寄件人", @"联系人", @"本人",
            @"账号", @"账户", @"绑定", @"尾号", @"默认", @"已设默认", @"上次使用", @"置顶",
            @"复制", @"修改", @"删除", @"编辑", @"姓名", @"名称", @"微信", @"微信号", @"快递"
        ]];
    });
    if (s.length < 2 || s.length > 4) return YES;
    return [stop containsObject:s];
}

static BOOL VSIsGenericNavTitle(NSString *s) {
    static NSSet<NSString *> *navStop = nil;
    static dispatch_once_t onceNav;
    dispatch_once(&onceNav, ^{
        navStop = [NSSet setWithArray:@[
            @"微信", @"QQ", @"消息", @"通讯录", @"联系人", @"发现", @"动态", @"我", @"频道",
            @"返回", @"设置", @"详情", @"聊天信息", @"聊天详情", @"群聊信息", @"搜索",
            @"全部", @"取消", @"完成", @"编辑", @"保存", @"收货地址", @"在线",
            @"WiFi在线", @"5G在线", @"4G在线", @"手机在线", @"对方正在输入", @"对方正在输入..."
        ]];
    });
    NSString *trimmed = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return YES;
    return [navStop containsObject:trimmed];
}

static BOOL VSIsRoleBadgeOnly(NSString *s) {
    static NSSet<NSString *> *badges = nil;
    static dispatch_once_t onceB;
    dispatch_once(&onceB, ^{
        badges = [NSSet setWithArray:@[@"群主", @"管理员", @"管理", @"房主", @"楼主", @"作者", @"机器人", @"官方"]];
    });
    return [badges containsObject:s];
}

static CGRect VSVisionRectToScreen(CGRect norm, CGSize screenSize) {
    return CGRectMake(
        norm.origin.x * screenSize.width,
        (1.0 - norm.origin.y - norm.size.height) * screenSize.height,
        norm.size.width * screenSize.width,
        norm.size.height * screenSize.height
    );
}

static NSArray<NSDictionary *> *VSAnalyzeOCRTextResults(
    NSArray *textResults,
    NSArray<VSRegRule *> *rules,
    CGSize screenSize,
    BOOL maskPhone,
    BOOL maskAddress,
    NSArray<NSDictionary *> *chatAvatars,
    BOOL maskChatNicknames,
    BOOL maskChatTitle
) {
    if (textResults.count == 0) return @[];

    SEL topCandSel  = NSSelectorFromString(@"topCandidates:");
    SEL strSel      = NSSelectorFromString(@"string");
    SEL bboxSel     = NSSelectorFromString(@"boundingBox");
    SEL rangeBoxSel = NSSelectorFromString(@"boundingBoxForRange:error:");

    NSMutableArray<VSOCRToken *> *tokens = [NSMutableArray arrayWithCapacity:textResults.count];
    for (id obs in textResults) {
        NSArray *cands = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(obs, topCandSel, 1);
        id cand = cands.firstObject;
        if (!cand) continue;
        NSString *str = ((id (*)(id, SEL))objc_msgSend)(cand, strSel);
        if (![str isKindOfClass:[NSString class]] || str.length == 0) continue;
        CGRect norm = ((CGRect (*)(id, SEL))objc_msgSend)(obs, bboxSel);
        VSOCRToken *tok = [VSOCRToken new];
        tok.text = str;
        tok.rect = VSVisionRectToScreen(norm, screenSize);
        tok.obs  = obs;
        tok.cand = cand;
        [tokens addObject:tok];
    }
    if (tokens.count == 0) return @[];

    [tokens sortUsingComparator:^NSComparisonResult(VSOCRToken *a, VSOCRToken *b) {
        CGFloat ya = CGRectGetMidY(a.rect);
        CGFloat yb = CGRectGetMidY(b.rect);
        if (ya < yb) return NSOrderedAscending;
        if (ya > yb) return NSOrderedDescending;
        return (a.rect.origin.x < b.rect.origin.x) ? NSOrderedAscending : NSOrderedDescending;
    }];

    NSMutableArray<NSMutableArray<VSOCRToken *> *> *rows = [NSMutableArray array];
    for (VSOCRToken *tok in tokens) {
        BOOL placed = NO;
        CGFloat tMidY = CGRectGetMidY(tok.rect);
        for (NSMutableArray<VSOCRToken *> *row in rows) {
            VSOCRToken *ref = row.firstObject;
            CGFloat rMidY = CGRectGetMidY(ref.rect);
            CGFloat tol = MAX(ref.rect.size.height, tok.rect.size.height) * 0.62;
            if (fabs(tMidY - rMidY) <= MAX(tol, 10.0)) {
                [row addObject:tok];
                placed = YES;
                break;
            }
        }
        if (!placed) {
            [rows addObject:[NSMutableArray arrayWithObject:tok]];
        }
    }

    NSMutableArray<NSString *> *rowTexts = [NSMutableArray arrayWithCapacity:rows.count];
    NSMutableArray<NSValue *>  *rowRects = [NSMutableArray arrayWithCapacity:rows.count];
    NSMutableArray<NSNumber *> *rowHasAddr = [NSMutableArray arrayWithCapacity:rows.count];

    for (NSMutableArray<VSOCRToken *> *row in rows) {
        [row sortUsingComparator:^NSComparisonResult(VSOCRToken *a, VSOCRToken *b) {
            return (a.rect.origin.x < b.rect.origin.x) ? NSOrderedAscending : NSOrderedDescending;
        }];
        NSMutableString *joined = [NSMutableString string];
        CGRect uRect = CGRectNull;
        for (VSOCRToken *tok in row) {
            if (joined.length > 0) [joined appendString:@" "];
            NSUInteger loc = joined.length;
            [joined appendString:tok.text];
            tok.rowRange = NSMakeRange(loc, tok.text.length);
            uRect = CGRectIsNull(uRect) ? tok.rect : CGRectUnion(uRect, tok.rect);
        }
        [rowTexts addObject:joined];
        [rowRects addObject:[NSValue valueWithCGRect:uRect]];
        [rowHasAddr addObject:@NO];
    }

    NSMutableArray<NSDictionary *> *found = [NSMutableArray array];

    static NSRegularExpression *nameOnlyRx = nil;
    static NSRegularExpression *actionRowRx = nil;
    static NSRegularExpression *addrContRx = nil;
    static NSRegularExpression *timeLineRx = nil;
    static NSRegularExpression *pureBadgeRx = nil;
    static dispatch_once_t onceRx;
    dispatch_once(&onceRx, ^{
        nameOnlyRx  = [NSRegularExpression regularExpressionWithPattern:@"^[\\u4e00-\\u9fa5]{2,4}$" options:0 error:nil];
        actionRowRx = [NSRegularExpression regularExpressionWithPattern:@"(?:已设默认|添加收货地址|新建收货地址|置顶|复制|修改|删除|保存地址)" options:0 error:nil];
        addrContRx  = [NSRegularExpression regularExpressionWithPattern:@"(?:道|路|街|巷|弄|村|镇|乡|区|县|号|栋|幢|楼|单元|室|层|座|店|小区|花园|大厦|广场|公寓|园区|组|队|旁|对面|附近)|\\d+\\s*(?:号|室|栋|楼|层|座)" options:0 error:nil];
        timeLineRx  = [NSRegularExpression regularExpressionWithPattern:@"^(?:(?:星期[一二三四五六日天]|周[一二三四五六日天]|昨天|前天|今天|刚刚|上午|下午|凌晨|晚上|中午|\\d{1,2}月\\d{1,2}日|\\d{4}[/-]\\d{1,2}[/-]\\d{1,2}|\\d{1,2}:\\d{2})\\s*)+$" options:0 error:nil];
        pureBadgeRx = [NSRegularExpression regularExpressionWithPattern:@"^(?:\\d{1,4}\\+?|\\(\\d+\\)|[<＜>＞•·…≡+×✕\\-—\\s]+)$" options:0 error:nil];
    });

    NSCharacterSet *trimPunct = [NSCharacterSet characterSetWithCharactersInString:@" ,，、:：;；·-"];

    for (NSUInteger rIdx = 0; rIdx < rows.count; rIdx++) {
        NSArray<VSOCRToken *> *row = rows[rIdx];
        NSString *merged = rowTexts[rIdx];

        for (NSUInteger tIdx = 0; tIdx < row.count; tIdx++) {
            VSOCRToken *tok = row[tIdx];
            for (VSRegRule *rule in rules) {
                NSArray<NSTextCheckingResult *> *matches = [rule.regex matchesInString:tok.text options:0 range:NSMakeRange(0, tok.text.length)];
                for (NSTextCheckingResult *m in matches) {
                    if (m.range.location == NSNotFound || m.range.length == 0) continue;

                    CGRect rect;
                    if ([rule.prefKey isEqualToString:@"maskAddress"] && ((double)m.range.length / (double)tok.text.length) >= 0.45) {
                        rect = tok.rect;
                    } else {
                        NSError *boxErr = nil;
                        id subBox = ((id (*)(id, SEL, NSRange, NSError **))objc_msgSend)(tok.cand, rangeBoxSel, m.range, &boxErr);
                        CGRect norm = ((CGRect (*)(id, SEL))objc_msgSend)(subBox ?: tok.obs, bboxSel);
                        rect = VSVisionRectToScreen(norm, screenSize);
                    }
                    rect = CGRectInset(rect, -5.0, -3.5);
                    [found addObject:@{
                        @"rect": [NSValue valueWithCGRect:rect],
                        @"label": rule.maskLabel ?: @"隐私已遮挡"
                    }];

                    if ([rule.prefKey isEqualToString:@"maskAddress"]) {
                        rowHasAddr[rIdx] = @YES;
                    }

                    if (maskPhone && [rule.prefKey isEqualToString:@"maskPhone"]) {
                        if (m.range.location >= 2) {
                            NSString *prefix = [[tok.text substringToIndex:m.range.location] stringByTrimmingCharactersInSet:trimPunct];
                            if (nameOnlyRx && [nameOnlyRx numberOfMatchesInString:prefix options:0 range:NSMakeRange(0, prefix.length)] > 0 && !VSIsIgnoredNamePrefix(prefix)) {
                                NSError *nErr = nil;
                                NSRange nRange = NSMakeRange(0, m.range.location);
                                id nBox = ((id (*)(id, SEL, NSRange, NSError **))objc_msgSend)(tok.cand, rangeBoxSel, nRange, &nErr);
                                if (nBox) {
                                    CGRect nr = CGRectInset(VSVisionRectToScreen(((CGRect (*)(id, SEL))objc_msgSend)(nBox, bboxSel), screenSize), -4.0, -3.5);
                                    [found addObject:@{@"rect": [NSValue valueWithCGRect:nr], @"label": @"姓名已遮挡"}];
                                }
                            }
                        } else if (tIdx > 0) {
                            VSOCRToken *prevTok = row[tIdx - 1];
                            NSString *candName = [prevTok.text stringByTrimmingCharactersInSet:trimPunct];
                            if (nameOnlyRx && [nameOnlyRx numberOfMatchesInString:candName options:0 range:NSMakeRange(0, candName.length)] > 0 && !VSIsIgnoredNamePrefix(candName)) {
                                CGRect nr = CGRectInset(prevTok.rect, -4.0, -3.5);
                                [found addObject:@{@"rect": [NSValue valueWithCGRect:nr], @"label": @"姓名已遮挡"}];
                            }
                        }
                    }
                }
            }
        }

        if (maskAddress && row.count >= 1) {
            for (VSRegRule *rule in rules) {
                if (![rule.prefKey isEqualToString:@"maskAddress"]) continue;
                NSArray<NSTextCheckingResult *> *matches = [rule.regex matchesInString:merged options:0 range:NSMakeRange(0, merged.length)];
                for (NSTextCheckingResult *m in matches) {
                    if (m.range.location == NSNotFound || m.range.length == 0) continue;
                    CGRect unionRect = CGRectNull;
                    for (VSOCRToken *tok in row) {
                        NSRange inter = NSIntersectionRange(tok.rowRange, m.range);
                        if (inter.length == 0) continue;
                        CGRect pieceRect;
                        if (((double)inter.length / (double)tok.rowRange.length) >= 0.45) {
                            pieceRect = tok.rect;
                        } else {
                            NSRange localRange = NSMakeRange(inter.location - tok.rowRange.location, inter.length);
                            NSError *bErr = nil;
                            id sb = ((id (*)(id, SEL, NSRange, NSError **))objc_msgSend)(tok.cand, rangeBoxSel, localRange, &bErr);
                            pieceRect = VSVisionRectToScreen(((CGRect (*)(id, SEL))objc_msgSend)(sb ?: tok.obs, bboxSel), screenSize);
                        }
                        unionRect = CGRectIsNull(unionRect) ? pieceRect : CGRectUnion(unionRect, pieceRect);
                    }
                    if (!CGRectIsNull(unionRect)) {
                        unionRect = CGRectInset(unionRect, -5.0, -3.5);
                        [found addObject:@{
                            @"rect": [NSValue valueWithCGRect:unionRect],
                            @"label": @"地址已遮挡"
                        }];
                        rowHasAddr[rIdx] = @YES;
                    }
                }
            }
        }
    }

    if (maskAddress && rows.count >= 2) {
        for (NSUInteger i = 0; i < rows.count; i++) {
            if (![rowHasAddr[i] boolValue]) continue;
            CGRect prevRect = [rowRects[i] CGRectValue];
            for (NSUInteger step = 1; step <= 2 && (i + step) < rows.count; step++) {
                NSUInteger j = i + step;
                if ([rowHasAddr[j] boolValue]) {
                    prevRect = [rowRects[j] CGRectValue];
                    continue;
                }
                CGRect nextRect = [rowRects[j] CGRectValue];
                NSString *nextText = rowTexts[j];
                CGFloat gap = nextRect.origin.y - CGRectGetMaxY(prevRect);
                CGFloat maxGap = MAX(prevRect.size.height, 18.0) * 1.55;
                if (gap < -4.0 || gap > maxGap) break;
                if (nextRect.origin.x > MAX(prevRect.origin.x + 60.0, 90.0)) break;
                if (actionRowRx && [actionRowRx numberOfMatchesInString:nextText options:0 range:NSMakeRange(0, nextText.length)] > 0) break;

                if (addrContRx && [addrContRx numberOfMatchesInString:nextText options:0 range:NSMakeRange(0, nextText.length)] > 0) {
                    CGRect contRect = CGRectInset(nextRect, -5.0, -3.5);
                    [found addObject:@{
                        @"rect": [NSValue valueWithCGRect:contRect],
                        @"label": @"地址已遮挡"
                    }];
                    rowHasAddr[j] = @YES;
                    prevRect = nextRect;
                } else {
                    break;
                }
            }
        }
    }

    NSMutableSet<NSString *> *detectedNicknames = [NSMutableSet set];
    if (maskChatNicknames && chatAvatars.count > 0) {
        for (NSDictionary *av in chatAvatars) {
            NSValue *rawVal = av[@"rawRect"] ?: av[@"rect"];
            if (!rawVal) continue;
            CGRect avRect = [rawVal CGRectValue];
            NSInteger side = [av[@"side"] integerValue];
            CGFloat avH = avRect.size.height;
            if (avH < 20.0) continue;

            CGFloat avMinY = CGRectGetMinY(avRect);
            CGFloat avMinX = CGRectGetMinX(avRect);
            CGFloat avMaxX = CGRectGetMaxX(avRect);

            for (NSUInteger rIdx = 0; rIdx < rows.count; rIdx++) {
                NSArray<VSOCRToken *> *row = rows[rIdx];
                CGRect rRect = [rowRects[rIdx] CGRectValue];
                NSString *rText = [rowTexts[rIdx] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (rText.length == 0) continue;
                if (timeLineRx && [timeLineRx numberOfMatchesInString:rText options:0 range:NSMakeRange(0, rText.length)] > 0) continue;

                CGFloat rMidY = CGRectGetMidY(rRect);
                CGFloat rMaxY = CGRectGetMaxY(rRect);
                if (rRect.size.height > avH * 0.62) continue;
                if (rMidY < avMinY - avH * 0.20 || rMidY > avMinY + avH * 0.38) continue;
                if (rMaxY > avMinY + avH * 0.50) continue;

                CGRect nickUnion = CGRectNull;
                NSMutableArray<NSString *> *nickParts = [NSMutableArray array];
                if (side == 0) {
                    CGFloat prevMaxX = avMaxX;
                    BOOL started = NO;
                    for (VSOCRToken *tok in row) {
                        CGFloat tMinX = CGRectGetMinX(tok.rect);
                        CGFloat tMaxX = CGRectGetMaxX(tok.rect);
                        if (tMaxX <= avMaxX) continue;
                        if (!started) {
                            if (tMinX >= avMaxX - 4.0 && tMinX <= avMaxX + avH * 1.25 && tMaxX <= screenSize.width * 0.86) {
                                nickUnion = tok.rect;
                                prevMaxX = tMaxX;
                                started = YES;
                                [nickParts addObject:tok.text];
                            }
                        } else {
                            if ((tMinX - prevMaxX) <= avH * 1.15 && tMaxX <= screenSize.width * 0.86) {
                                nickUnion = CGRectUnion(nickUnion, tok.rect);
                                prevMaxX = tMaxX;
                                [nickParts addObject:tok.text];
                            } else {
                                break;
                            }
                        }
                    }
                } else {
                    CGFloat prevMinX = avMinX;
                    BOOL started = NO;
                    for (NSInteger tIdx = (NSInteger)row.count - 1; tIdx >= 0; tIdx--) {
                        VSOCRToken *tok = row[(NSUInteger)tIdx];
                        CGFloat tMinX = CGRectGetMinX(tok.rect);
                        CGFloat tMaxX = CGRectGetMaxX(tok.rect);
                        if (tMinX >= avMinX) continue;
                        if (!started) {
                            if (tMaxX <= avMinX + 4.0 && tMaxX >= avMinX - avH * 1.25 && tMinX >= screenSize.width * 0.14) {
                                nickUnion = tok.rect;
                                prevMinX = tMinX;
                                started = YES;
                                [nickParts insertObject:tok.text atIndex:0];
                            }
                        } else {
                            if ((prevMinX - tMaxX) <= avH * 1.15 && tMinX >= screenSize.width * 0.14) {
                                nickUnion = CGRectUnion(nickUnion, tok.rect);
                                prevMinX = tMinX;
                                [nickParts insertObject:tok.text atIndex:0];
                            } else {
                                break;
                            }
                        }
                    }
                }

                if (!CGRectIsNull(nickUnion) && nickUnion.size.width <= screenSize.width * 0.72) {
                    CGRect padded = CGRectInset(nickUnion, -5.0, -3.0);
                    if (padded.size.width < 26.0) {
                        CGFloat extra = (26.0 - padded.size.width) * 0.5;
                        padded = CGRectInset(padded, -extra, 0.0);
                    }
                    if (padded.size.height < 16.0) {
                        CGFloat extraH = (16.0 - padded.size.height) * 0.5;
                        padded = CGRectInset(padded, 0.0, -extraH);
                    }
                    [found addObject:@{
                        @"rect": [NSValue valueWithCGRect:padded],
                        @"label": @"昵称已遮挡"
                    }];

                    for (NSString *part in nickParts) {
                        NSString *cleanPart = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                        if (cleanPart.length >= 2 && !VSIsRoleBadgeOnly(cleanPart)) {
                            [detectedNicknames addObject:cleanPart];
                        }
                    }
                    break;
                }
            }
        }

        if (detectedNicknames.count > 0) {
            for (VSOCRToken *tok in tokens) {
                for (NSString *nick in detectedNicknames) {
                    NSString *p1 = [nick stringByAppendingString:@"："];
                    NSString *p2 = [nick stringByAppendingString:@":"];
                    if ([tok.text hasPrefix:p1] || [tok.text hasPrefix:p2]) {
                        NSError *qErr = nil;
                        id qBox = ((id (*)(id, SEL, NSRange, NSError **))objc_msgSend)(tok.cand, rangeBoxSel, NSMakeRange(0, nick.length), &qErr);
                        if (qBox) {
                            CGRect qr = CGRectInset(VSVisionRectToScreen(((CGRect (*)(id, SEL))objc_msgSend)(qBox, bboxSel), screenSize), -4.0, -3.0);
                            [found addObject:@{
                                @"rect": [NSValue valueWithCGRect:qr],
                                @"label": @"昵称已遮挡"
                            }];
                        }
                        break;
                    }
                }
            }
        }
    }

    if (maskChatTitle && chatAvatars.count > 0) {
        CGFloat minAvatarY = screenSize.height;
        for (NSDictionary *av in chatAvatars) {
            NSValue *rawVal = av[@"rawRect"] ?: av[@"rect"];
            if (rawVal) {
                CGFloat ay = CGRectGetMinY([rawVal CGRectValue]);
                if (ay < minAvatarY) minAvatarY = ay;
            }
        }

        CGFloat navMinY = screenSize.height * 0.046;
        CGFloat navMidMin = screenSize.height * 0.052;
        CGFloat navMidMax = screenSize.height * 0.098;

        for (NSUInteger rIdx = 0; rIdx < rows.count; rIdx++) {
            NSArray<VSOCRToken *> *row = rows[rIdx];
            CGRect rRect = [rowRects[rIdx] CGRectValue];
            CGFloat rMidY = CGRectGetMidY(rRect);
            if (CGRectGetMinY(rRect) < navMinY) continue;
            if (rMidY < navMidMin || rMidY > navMidMax) continue;
            if (rMidY >= minAvatarY) continue;

            CGRect titleUnion = CGRectNull;
            NSMutableString *titleText = [NSMutableString string];
            for (VSOCRToken *tok in row) {
                CGFloat tMidX = CGRectGetMidX(tok.rect);
                if (tMidX < screenSize.width * 0.14 || tMidX > screenSize.width * 0.86) continue;
                NSString *clean = [tok.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (clean.length == 0) continue;
                if (pureBadgeRx && [pureBadgeRx numberOfMatchesInString:clean options:0 range:NSMakeRange(0, clean.length)] > 0) continue;
                if (VSIsGenericNavTitle(clean)) continue;

                titleUnion = CGRectIsNull(titleUnion) ? tok.rect : CGRectUnion(titleUnion, tok.rect);
                if (titleText.length > 0) [titleText appendString:@" "];
                [titleText appendString:clean];
            }

            if (!CGRectIsNull(titleUnion) && titleText.length > 0 && !VSIsGenericNavTitle(titleText)) {
                CGRect padded = CGRectInset(titleUnion, -6.0, -4.0);
                [found addObject:@{
                    @"rect": [NSValue valueWithCGRect:padded],
                    @"label": @"标题已遮挡"
                }];
                break;
            }
        }
    }

    return found;
}

#endif
