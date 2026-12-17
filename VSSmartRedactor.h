#ifndef VEILSHOT_SMART_REDACTOR_H
#define VEILSHOT_SMART_REDACTOR_H

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/message.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

static NSArray<NSDictionary *> *VSDetectChatAvatarsInImage(CGImageRef cgImg, CGSize screenSize) {
    if (!cgImg || screenSize.width < 100.0 || screenSize.height < 100.0) return @[];

    size_t srcW = CGImageGetWidth(cgImg);
    size_t srcH = CGImageGetHeight(cgImg);
    if (srcW < 100 || srcH < 100) return @[];

    int dw = 390;
    int dh = (int)llround((double)dw * (double)srcH / (double)srcW);
    if (dh < 200 || dh > 2000) return @[];

    uint8_t *buf = (uint8_t *)calloc((size_t)dw * (size_t)dh * 4, 1);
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

    uint8_t *diff = (uint8_t *)malloc((size_t)dw * (size_t)dh);
    if (!diff) {
        free(buf);
        return @[];
    }
    for (int y = 0; y < dh; y++) {
        for (int x = 0; x < dw; x++) {
            size_t idx = ((size_t)y * (size_t)dw + (size_t)x) * 4;
            int dr = abs((int)buf[idx]     - bgR);
            int dg = abs((int)buf[idx + 1] - bgG);
            int db = abs((int)buf[idx + 2] - bgB);
            int md = dr > dg ? dr : dg;
            if (db > md) md = db;
            diff[(size_t)y * (size_t)dw + (size_t)x] = (uint8_t)(md > 255 ? 255 : md);
        }
    }

    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    double scaleX = screenSize.width / (double)dw;
    double scaleY = screenSize.height / (double)dh;

    int rowLen = yEnd - yStart;
    uint8_t *rowActive = (uint8_t *)calloc((size_t)rowLen, 1);

    for (int side = 0; side < 2; side++) {
        int x0 = (side == 0) ? 4 : (dw - 74);
        int x1 = (side == 0) ? 74 : (dw - 4);
        int stripW = x1 - x0;
        if (stripW <= 20) continue;

        for (int r = 0; r < rowLen; r++) {
            int y = yStart + r;
            int activePx = 0;
            for (int x = x0; x < x1; x++) {
                if (diff[(size_t)y * (size_t)dw + (size_t)x] > 16) activePx++;
            }
            rowActive[r] = (activePx >= 16) ? 1 : 0;
        }

        BOOL inSeg = NO;
        int segStart = 0;
        for (int r = 0; r <= rowLen; r++) {
            BOOL val = (r < rowLen) ? (rowActive[r] != 0) : NO;
            if (val && !inSeg) {
                inSeg = YES;
                segStart = r;
            } else if (!val && inSeg) {
                inSeg = NO;
                int segH = r - segStart;
                if (segH < 28 || segH > 68) continue;

                int sy0 = yStart + segStart;
                int sy1 = yStart + r;

                uint8_t colActive[80] = {0};
                int firstCol = -1, lastCol = -1;
                int colThresh = (int)(segH * 0.40);
                for (int cx = 0; cx < stripW && cx < 80; cx++) {
                    int cnt = 0;
                    for (int y = sy0; y < sy1; y++) {
                        if (diff[(size_t)y * (size_t)dw + (size_t)(x0 + cx)] > 16) cnt++;
                    }
                    if (cnt >= colThresh) {
                        colActive[cx] = 1;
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
                    for (int cx = bx0; cx < stripW && cx < 80; cx++) {
                        if (colActive[cx]) {
                            bx1 = cx;
                            gap = 0;
                        } else {
                            gap++;
                            if (gap >= 3) break;
                        }
                    }
                } else {
                    bx1 = lastCol;
                    bx0 = bx1;
                    int gap = 0;
                    for (int cx = bx1; cx >= 0; cx--) {
                        if (colActive[cx]) {
                            bx0 = cx;
                            gap = 0;
                        } else {
                            gap++;
                            if (gap >= 3) break;
                        }
                    }
                }

                int bw = bx1 - bx0 + 1;
                double aspect = (double)bw / (double)segH;
                if (bw < 28 || bw > 68 || aspect < 0.76 || aspect > 1.30) continue;

                int ax0 = x0 + bx0;
                int ax1 = x0 + bx1 + 1;

                int gx0 = (side == 0) ? (ax1 + 1) : (ax0 - 4);
                int gx1 = (side == 0) ? (ax1 + 4) : (ax0 - 1);
                if (gx0 < 0) gx0 = 0;
                if (gx1 > dw) gx1 = dw;
                if (gx1 > gx0) {
                    int busy = 0, total = 0;
                    for (int y = sy0; y < sy1; y++) {
                        for (int x = gx0; x < gx1; x++) {
                            if (diff[(size_t)y * (size_t)dw + (size_t)x] > 16) busy++;
                            total++;
                        }
                    }
                    if (total > 0 && ((double)busy / (double)total) > 0.50) continue;
                }

                int cy0 = sy0 + (int)(segH * 0.15);
                int cy1 = sy1 - (int)(segH * 0.15);
                int cx0 = ax0 + (int)(bw * 0.15);
                int cx1 = ax1 - (int)(bw * 0.15);
                if (cy1 <= cy0 + 4 || cx1 <= cx0 + 4) continue;

                double sumR = 0, sumG = 0, sumB = 0;
                double sumR2 = 0, sumG2 = 0, sumB2 = 0;
                int corePx = 0, coreFilled = 0;
                double gradSum = 0;
                int gradCnt = 0;

                for (int y = cy0; y < cy1; y++) {
                    for (int x = cx0; x < cx1; x++) {
                        size_t idx = ((size_t)y * (size_t)dw + (size_t)x) * 4;
                        double rVal = buf[idx], gVal = buf[idx + 1], bVal = buf[idx + 2];
                        sumR += rVal; sumG += gVal; sumB += bVal;
                        sumR2 += rVal * rVal; sumG2 += gVal * gVal; sumB2 += bVal * bVal;
                        if (diff[(size_t)y * (size_t)dw + (size_t)x] > 14) coreFilled++;
                        corePx++;

                        if (x + 1 < cx1) {
                            size_t rIdx = idx + 4;
                            gradSum += fabs(rVal - buf[rIdx]) + fabs(gVal - buf[rIdx + 1]) + fabs(bVal - buf[rIdx + 2]);
                            gradCnt += 3;
                        }
                        if (y + 1 < cy1) {
                            size_t dIdx = ((size_t)(y + 1) * (size_t)dw + (size_t)x) * 4;
                            gradSum += fabs(rVal - buf[dIdx]) + fabs(gVal - buf[dIdx + 1]) + fabs(bVal - buf[dIdx + 2]);
                            gradCnt += 3;
                        }
                    }
                }
                if (corePx == 0) continue;
                double coreFill = (double)coreFilled / (double)corePx;
                double varR = fmax(0.0, (sumR2 / corePx) - (sumR / corePx) * (sumR / corePx));
                double varG = fmax(0.0, (sumG2 / corePx) - (sumG / corePx) * (sumG / corePx));
                double varB = fmax(0.0, (sumB2 / corePx) - (sumB / corePx) * (sumB / corePx));
                double stdRGB = (sqrt(varR) + sqrt(varG) + sqrt(varB)) / 3.0;
                double grad = (gradCnt > 0) ? (gradSum / (double)gradCnt) : 0.0;

                if (coreFill >= 0.70 && (stdRGB >= 14.0 || grad >= 10.0)) {
                    CGRect rect = CGRectMake(ax0 * scaleX, sy0 * scaleY, bw * scaleX, segH * scaleY);
                    rect = CGRectInset(rect, -2.5, -2.5);
                    [results addObject:@{
                        @"rect": [NSValue valueWithCGRect:rect],
                        @"label": @"头像已遮挡"
                    }];
                }
            }
        }
    }

    free(rowActive);
    free(diff);
    free(buf);
    return results;
}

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
    BOOL maskAddress
) {
    if (textResults.count == 0) return @[];

    SEL topCandSel = NSSelectorFromString(@"topCandidates:");
    SEL strSel     = NSSelectorFromString(@"string");
    SEL bboxSel    = NSSelectorFromString(@"boundingBox");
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
    static dispatch_once_t onceRx;
    dispatch_once(&onceRx, ^{
        nameOnlyRx = [NSRegularExpression regularExpressionWithPattern:@"^[\\u4e00-\\u9fa5]{2,4}$" options:0 error:nil];
        actionRowRx = [NSRegularExpression regularExpressionWithPattern:@"(?:已设默认|添加收货地址|新建收货地址|置顶|复制|修改|删除|保存地址)" options:0 error:nil];
        addrContRx = [NSRegularExpression regularExpressionWithPattern:@"(?:道|路|街|巷|弄|村|镇|乡|区|县|号|栋|幢|楼|单元|室|层|座|店|小区|花园|大厦|广场|公寓|园区|组|队|旁|对面|附近)|\\d+\\s*(?:号|室|栋|楼|层|座)" options:0 error:nil];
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

    return found;
}

#endif
