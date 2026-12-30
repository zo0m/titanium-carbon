/**
 * Titanium SDK
 * Copyright TiDev, Inc. 04/07/2022-Present. All Rights Reserved.
 * Licensed under the terms of the Apache Public License
 * Please see the LICENSE included with this distribution for details.
 */
#import "TiUIListItem.h"
#import <TitaniumKit/TiLogServer.h>
#import <TitaniumKit/TiUtils.h>
#import <XCTest/XCTest.h>
#import <arpa/inet.h>
#import <malloc/malloc.h>
#import <netinet/in.h>
#import <sys/socket.h>

static size_t memoryInUse(void) {
  malloc_statistics_t statistics;
  malloc_zone_statistics(NULL, &statistics);
  return statistics.size_in_use;
}

static NSUInteger liveItems;

@interface CountedItem : NSObject
@end
@implementation CountedItem
- (instancetype)init {
  liveItems++;
  return [super init];
}
- (void)dealloc {
  liveItems--;
  [super dealloc];
}
@end

@interface TiUtils (MemoryTests)
+ (id)stripInvalidJSONPayload:(id)payload;
@end

@interface MemoryTests : XCTestCase
@end

@implementation MemoryTests

- (void)testListItemReleasesReplacedData {
  liveItems = 0;
  @autoreleasepool {
    TiUIListItem *cell =
        [[TiUIListItem alloc] initWithStyle:UITableViewCellStyleDefault
                            reuseIdentifier:@"cell"
                                      proxy:nil];
    // The list view measures rows with one cell, without preparing it for reuse.
    for (int i = 0; i < 100; i++) {
      @autoreleasepool {
        NSDictionary *item =
            @{@"value" : [[[CountedItem alloc] init] autorelease]};
        [cell setDataItem:item];
        [cell setDataItem:item];
        XCTAssertEqual(cell.dataItem, item);
      }
    }
    XCTAssertEqual(liveItems, 1);
    [cell prepareForReuse];
    XCTAssertEqual(liveItems, 0);
    [cell release];
  }
}

- (void)testStringifyingDatesDoesNotLeak {
  NSDate *date = [NSDate dateWithTimeIntervalSince1970:1.5];
  NSDictionary *payload =
      @{@"at" : date, @"nested" : @{@"at" : date, @"inner" : @{@"n" : @1}}};
  XCTAssertEqualObjects([TiUtils stripInvalidJSONPayload:payload],
                        (@{
                          @"at" : @"1970-01-01T00:00:01.500Z",
                          @"nested" : @{
                            @"at" : @"1970-01-01T00:00:01.500Z",
                            @"inner" : @{@"n" : @1}
                          }
                        }));
  size_t before = memoryInUse();
  for (int i = 0; i < 1000; i++) {
    @autoreleasepool {
      [TiUtils jsonStringify:payload];
    }
  }
  XCTAssertLessThan((long)memoryInUse() - (long)before, 1024 * 1024);
}

- (void)testLogServerReleasesSentLines {
  TiLogServer *server = [[[TiLogServer alloc] init] autorelease];
  int port = 20000 + getpid() % 20000;
  server.port = port;
  [server start];
  int client = socket(PF_INET, SOCK_STREAM, IPPROTO_TCP);
  struct sockaddr_in address = {.sin_len = sizeof(address),
                                .sin_family = AF_INET,
                                .sin_port = htons(port),
                                .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
  XCTAssertEqual(
      connect(client, (struct sockaddr *)&address, sizeof(address)), 0);

  // The server sends its headers once the connection is registered.
  char buffer[64 * 1024];
  XCTAssertGreaterThan(recv(client, buffer, sizeof(buffer), 0), 0);

  NSString *line = [@"" stringByPaddingToLength:10000
                                     withString:@"x"
                                startingAtIndex:0];
  size_t before = memoryInUse();
  for (int i = 0; i < 2000; i++) {
    @autoreleasepool {
      [server log:line];
    }
    for (size_t left = line.length + 2; left > 0;) {
      ssize_t count = recv(client, buffer, MIN(left, sizeof(buffer)), 0);
      if (count <= 0) {
        XCTFail(@"connection closed after %d lines", i);
        return;
      }
      left -= count;
    }
  }
  XCTAssertLessThan((long)memoryInUse() - (long)before, 4 * 1024 * 1024);
  close(client);
  [server stop];
}

@end
