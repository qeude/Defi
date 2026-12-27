// Text questions macOS answers with the user's language and ICU, as Defi's app rules promise.
#import <Foundation/Foundation.h>
__asm__(".linker_option \"-framework\", \"Foundation\"");

static NSString *text(const uint8_t *bytes, size_t count) {
  return [[NSString alloc] initWithBytes:bytes length:count encoding:NSUTF8StringEncoding] ?: @"";
}

static uint64_t copyOut(NSString *value, uint8_t *out, size_t room) {
  NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
  if (data.length > room) return 0;
  memcpy(out, data.bytes, data.length);
  return data.length;
}

static NSRegularExpression *expression(NSString *pattern) {
  static NSCache<NSString *, id> *cache;
  static dispatch_once_t once;
  dispatch_once(&once, ^{ cache = [NSCache new]; });
  id found = [cache objectForKey:pattern];
  if (!found) {
    found = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil]
      ?: (id)NSNull.null;
    [cache setObject:found forKey:pattern];
  }
  return found == NSNull.null ? nil : found;
}

uint64_t defi_text_contains(const uint8_t *text_, size_t count, const uint8_t *part, size_t partCount) {
  @autoreleasepool { return [text(text_, count) localizedCaseInsensitiveContainsString:text(part, partCount)]; }
}

uint64_t defi_text_same(const uint8_t *a, size_t aCount, const uint8_t *b, size_t bCount) {
  @autoreleasepool { return [text(a, aCount) caseInsensitiveCompare:text(b, bCount)] == NSOrderedSame; }
}

uint64_t defi_text_pattern_valid(const uint8_t *pattern, size_t count) {
  @autoreleasepool { return expression(text(pattern, count)) != nil; }
}

uint64_t defi_text_matches(const uint8_t *pattern, size_t patternCount, const uint8_t *title, size_t count) {
  @autoreleasepool {
    NSString *value = text(title, count);
    return [expression(text(pattern, patternCount)) firstMatchInString:value options:0 range:NSMakeRange(0, value.length)] != nil;
  }
}

uint64_t defi_text_composed(const uint8_t *value, size_t count, uint8_t *out, size_t room) {
  @autoreleasepool { return copyOut(text(value, count).precomposedStringWithCanonicalMapping, out, room); }
}

/// Without case, accents or width, for searches.
uint64_t defi_text_folded(const uint8_t *value, size_t count, uint8_t *out, size_t room) {
  @autoreleasepool {
    NSStringCompareOptions options = NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch;
    return copyOut([text(value, count) stringByFoldingWithOptions:options locale:nil], out, room);
  }
}
