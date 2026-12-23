// Runs the engine against a real local seeder. Build and run with ./build.sh test
#import "../Sources/Engine.h"
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/create_torrent.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/bencode.hpp>
#include <sys/stat.h>
#include <arpa/inet.h>

#define CHECK(x) do { if (!(x)) { NSLog(@"FAILED line %d: %s", __LINE__, #x); exit(1); } } while (0)
using sp = lt::settings_pack;

static NSFileManager *fm = NSFileManager.defaultManager;

static lt::session seeder(bool encrypted) {
  sp s;
  s.set_str(sp::listen_interfaces, "127.0.0.1:0");
  s.set_bool(sp::enable_dht, false); s.set_bool(sp::enable_lsd, false); s.set_bool(sp::enable_upnp, false); s.set_bool(sp::enable_natpmp, false);
  if (!encrypted) { s.set_int(sp::in_enc_policy, sp::pe_disabled); s.set_int(sp::out_enc_policy, sp::pe_disabled); }
  return lt::session(lt::session_params(s));
}

// Answers every request with one peer and keeps what was asked.
static NSMutableArray<NSString *> *asked = [NSMutableArray array];
static int fakeTracker(int (^peerPort)(void)) {
  int fd = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in a{}; a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  socklen_t n = sizeof a;
  CHECK(bind(fd, (sockaddr *)&a, n) == 0 && listen(fd, 8) == 0 && getsockname(fd, (sockaddr *)&a, &n) == 0);
  [NSThread detachNewThreadWithBlock:^{
    for (int c; (c = accept(fd, nullptr, nullptr)) >= 0; close(c)) {
      char buf[4096]; ssize_t got = read(c, buf, sizeof buf);
      @synchronized (asked) { [asked addObject:[[NSString alloc] initWithBytes:buf length:MAX(got, 0) encoding:NSISOLatin1StringEncoding]]; }
      unsigned short p = htons(peerPort());
      std::string body = "d8:intervali1800e5:peers6:"; body += {127, 0, 0, 1}; body.append((char *)&p, 2); body += "e";
      std::string head = "HTTP/1.0 200 OK\r\nContent-Length: " + std::to_string(body.size()) + "\r\n\r\n" + body;
      write(c, head.data(), head.size());
    }
  }];
  return ntohs(a.sin_port);
}
static NSUInteger hits() { @synchronized (asked) { return asked.count; } }

static std::vector<char> make(NSString *root, std::vector<lt::create_file_entry> files, bool priv = false, std::string tracker = "http://tracker.invalid/announce") {
  lt::create_torrent t(std::move(files), 16384);
  t.add_tracker(tracker);
  t.add_tracker("udp://tracker2.invalid:80", 1);
  t.add_tracker("wss://tracker3.invalid/", 2);
  t.add_url_seed("http://webseed.invalid/");
  t.set_priv(priv);
  if (root) lt::set_piece_hashes(t, root.fileSystemRepresentation);
  else for (auto i : t.piece_range()) t.set_hash(i, lt::sha1_hash("aaaaaaaaaaaaaaaaaaaa"));
  std::vector<char> b;
  lt::bencode(std::back_inserter(b), t.generate());
  return b;
}
static NSData *nsdata(std::vector<char> const &b) { return [NSData dataWithBytes:b.data() length:b.size()]; }

static NSString *raw(NSString *path) { // hand-written v1 torrent with one file in a list
  NSMutableString *parts = [NSMutableString string];
  for (NSString *p in [path componentsSeparatedByString:@"/"]) [parts appendFormat:@"%lu:%@", [p lengthOfBytesUsingEncoding:4], p];
  return [NSString stringWithFormat:@"d4:infod5:filesld6:lengthi5e4:pathl%@eee4:name1:x12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee", parts];
}

static PBPoll *wait(PBEngine *e, double secs, BOOL (^ok)(PBPoll *)) {
  NSDate *end = [NSDate dateWithTimeIntervalSinceNow:secs];
  while (end.timeIntervalSinceNow > 0) { PBPoll *p = [e poll]; if (ok(p)) return p; usleep(100000); }
  return nil;
}

int main(int argc, char **argv) { @autoreleasepool {
  NSString *mode = @(argc > 1 ? argv[1] : "");
  NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  NSString *src = [tmp stringByAppendingPathComponent:@"src"], *dst = [tmp stringByAppendingPathComponent:@"dst"], *state = [tmp stringByAppendingPathComponent:@"state"];
  [fm createDirectoryAtPath:[src stringByAppendingPathComponent:@"pack"] withIntermediateDirectories:YES attributes:nil error:nil];
  [fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
  NSMutableData *movie = [NSMutableData dataWithLength:3000000];
  arc4random_buf(movie.mutableBytes, movie.length);
  NSString *installer = [src stringByAppendingPathComponent:@"pack/setup.pkg"], *film = [src stringByAppendingPathComponent:@"pack/film.mp4"];
  [movie writeToFile:film atomically:YES];
  chmod(film.fileSystemRepresentation, 0755);
  [[movie subdataWithRange:NSMakeRange(0, 200000)] writeToFile:installer atomically:YES];
  __block int seedPort = 1;
  int trackerPort = fakeTracker(^{ return seedPort; });
  bool useTracker = [mode isEqual:@"tracker"] || [mode isEqual:@"lock"];
  // Private, so only the tracker can supply peers.
  auto torrent = make(src, lt::list_files([src stringByAppendingPathComponent:@"pack"].fileSystemRepresentation), [mode isEqual:@"tracker"], useTracker ? "http://127.0.0.1:" + std::to_string(trackerPort) + "/announce" : "http://tracker.invalid/announce");
  NSData *file = nsdata(torrent);
  NSError *err;

  // Starts offline with the hardened settings.
  PBEngine *e = [[PBEngine alloc] initWithStateDirectory:state];
  NSLog(@"%@", e.testSettings);
  CHECK([e.testSettings hasPrefix:@"enc=0/0/2 lsd=0 upnp=0 natpmp=0 anon=1 dht=0 listen= "]);

  // Not part of the default run: needs the internet. Fetches only the file list of an openly licensed film.
  if ([mode isEqual:@"live"]) {
    [e setAllowed:YES interface:argc > 3 ? @(argv[3]) : nil];
    CHECK([e addMagnet:@(argv[2]) error:&err]);
    NSDate *t0 = NSDate.date;
    __block NSInteger most = 0;
    PBPoll *p = wait(e, 75, ^BOOL(PBPoll *p) { if (p.items.count) most = MAX(most, p.items[0].peers); return p.reviews.count > 0; });
    NSLog(@"live: %@ after %.0f s, most peers %ld, %@", p ? [NSString stringWithFormat:@"%@, %lu files", p.reviews[0].name, p.reviews[0].files.count] : @"NO METADATA", -t0.timeIntervalSinceNow, most, e.testSettings);
    exit(p ? 0 : 1);
  }

  if ([mode isEqual:@"refuse"]) {
  // Hostile and unsupported input is refused.
  CHECK(![e reviewTorrent:[@"garbage" dataUsingEncoding:4] error:&err]);
  CHECK(![e reviewTorrent:NSData.data error:&err]);
  for (NSString *target in @[@"5:a.txt", @"2:..3:etc", @"4:/etc"]) {
    NSString *t = [NSString stringWithFormat:@"d4:infod5:filesld6:lengthi5e4:pathl5:a.txteed4:attr1:l6:lengthi0e4:pathl1:le12:symlink pathl%@eee4:name1:p12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee", target];
    PBReview *sym = [e reviewTorrent:[t dataUsingEncoding:4] error:&err];
    NSLog(@"symlink to %@: %@", target, sym ? @"accepted" : err.localizedDescription);
    CHECK(!sym && [err.localizedDescription containsString:@"links"]);
  }
  CHECK(![e addMagnet:@"magnet:?dn=nothing" error:&err]);
  for (NSString *p in @[@"../../evil", @"/etc/evil", @"a/../../../evil"]) {
    PBReview *r = [e reviewTorrent:[raw(p) dataUsingEncoding:4] error:&err];
    if (!r) continue;
    for (PBFile *f in r.files) { NSLog(@"%@ became %@", p, f.name); CHECK(![f.name.pathComponents containsObject:@".."] && !f.name.isAbsolutePath); }
    [e discard:r];
  }
  PBReview *rtl = [e reviewTorrent:[raw(@"film\u202E4pm.command") dataUsingEncoding:4] error:&err];
  CHECK(!rtl || (![rtl.files[0].name containsString:@"\u202E"] && rtl.files[0].risky));
  if (rtl) [e discard:rtl];
  goto end;
  }

  {
  // Review lists files, flags the installer and keeps only real trackers.
  PBReview *r = [e reviewTorrent:file error:&err];
  CHECK(r && r.files.count == 2 && r.trackers == 2);
  NSMutableIndexSet *want = [NSMutableIndexSet indexSet];
  for (PBFile *f in r.files) if ([f.name isEqual:@"setup.pkg"]) CHECK(f.risky); else [want addIndex:f.index];
  CHECK(want.count == 1);
  CHECK([e start:r files:want folder:dst error:&err]);
  CHECK(![e reviewTorrent:file error:&err]); // duplicate

  lt::session seed = seeder(true), plain = seeder(false);
  for (auto *s : {&seed, &plain}) {
    auto p = lt::load_torrent_buffer({torrent.data(), std::ptrdiff_t(torrent.size())});
    p.trackers.clear(); p.url_seeds.clear(); p.save_path = src.fileSystemRepresentation;
    if ([mode isEqual:@"transfer"]) p.upload_limit = 400000;
    s->add_torrent(p);
  }
  sleep(2);

  if ([mode isEqual:@"plain"]) {
  // Blocked: nothing moves even with a peer offered.
  [e testAllowLocalPeersAndConnect:plain.listen_port()];
  CHECK(!wait(e, 3, ^BOOL(PBPoll *p) { return p.items[0].completed > 0 || p.items[0].state != PBStateBlocked; }));

  // A peer that refuses encryption gets nothing.
  [e setAllowed:YES interface:nil];
  [e testAllowLocalPeersAndConnect:plain.listen_port()];
  CHECK(!wait(e, 5, ^BOOL(PBPoll *p) { return p.items[0].completed > 0; }));
  goto end;
  }

  if ([mode isEqual:@"lock"]) {
  // VPN lock to an interface that does not exist: no listening, no transfer.
  [e setAllowed:YES interface:@"utun99"];
  [e testAllowLocalPeersAndConnect:seed.listen_port()];
  CHECK(!wait(e, 8, ^BOOL(PBPoll *p) { return p.items[0].completed > 0; }));
  CHECK([e.testSettings containsString:@"port=0 "]);
  CHECK(hits() == 0);
  goto end;
  }

  if ([mode isEqual:@"tracker"]) {
  seedPort = seed.listen_port();
  // Offline: the tracker hears nothing. Online: still nothing, because this one is on the local network.
  CHECK(hits() == 0);
  [e setAllowed:YES interface:nil];
  wait(e, 5, ^BOOL(PBPoll *p) { return NO; });
  CHECK(hits() == 0);
  // Lift only that rule, and the download completes from the tracker's peer alone, right after coming back online.
  [e setAllowed:NO interface:nil];
  [e testAllowLocalPeersAndConnect:0];
  [e setAllowed:YES interface:nil];
  CHECK(wait(e, 20, ^BOOL(PBPoll *p) { return p.finished == 1; }));
  NSLog(@"tracker was told: %@", asked[0]);
  CHECK([asked[0] hasPrefix:@"GET /announce?info_hash="] && ![asked[0].lowercaseString containsString:@"libtorrent"] && ![asked[0] containsString:@"-LT"]);
  for (NSString *q in asked) CHECK([q hasPrefix:@"GET /announce?"]);
  goto end;
  }

  if ([mode isEqual:@"transfer"]) {
  [e setAllowed:YES interface:nil];
  // The seeder is slowed, so the restart lands mid-download.
  [e testAllowLocalPeersAndConnect:seed.listen_port()];
  CHECK(wait(e, 20, ^BOOL(PBPoll *p) { return p.items[0].completed > 300000; }));
  [e shutdown]; e = nil;
  NSData *resume = [NSData dataWithContentsOfFile:[state stringByAppendingPathComponent:[r.key stringByAppendingString:@".resume"]]];
  auto has = ^BOOL(NSString *t) { return [resume rangeOfData:[t dataUsingEncoding:4] options:0 range:NSMakeRange(0, resume.length)].location != NSNotFound; };
  CHECK(resume && has(@"//tracker.invalid") && !has(@"webseed.invalid") && !has(@"tracker3.invalid"));

  e = [[PBEngine alloc] initWithStateDirectory:state];
  PBPoll *back = wait(e, 5, ^BOOL(PBPoll *p) { return p.items.count == 1 && p.items[0].completed > 0; });
  CHECK(back && back.items[0].completed < back.items[0].total);
  NSLog(@"resumed at %lld of %lld", back.items[0].completed, back.items[0].total);
  [e setAllowed:YES interface:nil];
  [e testAllowLocalPeersAndConnect:seed.listen_port()];
  CHECK(wait(e, 30, ^BOOL(PBPoll *p) { return p.finished == 1; }));
  PBItem *done = [e poll].items[0];
  NSString *got = [done.path stringByAppendingPathComponent:@"film.mp4"];
  CHECK(done.state == PBStateDone && [[NSData dataWithContentsOfFile:got] isEqual:movie]);
  CHECK(![fm fileExistsAtPath:[done.path stringByAppendingPathComponent:@"setup.pkg"]]);
  struct stat sb; stat(got.fileSystemRepresentation, &sb);
  CHECK((sb.st_mode & 0111) == 0);

  // Quitting after the last piece but before it is marked finished must still finish it.
  NSString *rf = [state stringByAppendingPathComponent:[r.key stringByAppendingString:@".resume"]];
  NSMutableData *rd = [NSMutableData dataWithContentsOfFile:rf];
  NSRange flag = [rd rangeOfData:[@"7:pb-donei1e" dataUsingEncoding:4] options:0 range:NSMakeRange(0, rd.length)];
  CHECK(flag.location != NSNotFound);
  [rd replaceBytesInRange:flag withBytes:"7:pb-donei0e"];
  [e shutdown];
  [rd writeToFile:rf atomically:YES];
  e = [[PBEngine alloc] initWithStateDirectory:state];
  [e setAllowed:YES interface:nil];
  CHECK(wait(e, 10, ^BOOL(PBPoll *p) { return p.finished == 1; }));

  // Finished survives a restart, and an existing file is never overwritten.
  [e shutdown];
  e = [[PBEngine alloc] initWithStateDirectory:state];
  CHECK([e poll].items[0].state == PBStateDone);
  [e remove:done.key];
  r = [e reviewTorrent:file error:&err];
  CHECK(r && ![e start:r files:want folder:dst error:&err]);
  NSLog(@"%@", err.localizedDescription);
  [e discard:r];

  goto end;
  }

  CHECK([mode isEqual:@"magnet"]);
  [e remove:r.key];
  // Magnet: fetch the file list, review, download elsewhere.
  auto p = lt::load_torrent_buffer({torrent.data(), std::ptrdiff_t(torrent.size())});
  p.info_hashes = p.ti->info_hashes();
  CHECK([e addMagnet:@(lt::make_magnet_uri(p).c_str()) error:&err]);
  [e setAllowed:YES interface:nil];
  [e testAllowLocalPeersAndConnect:seed.listen_port()];
  __block PBReview *mr;
  CHECK(wait(e, 20, ^BOOL(PBPoll *p) { mr = p.reviews.firstObject; return mr != nil; }));
  CHECK([e poll].items.count == 0 && mr.files.count == 2);
  NSString *dst2 = [tmp stringByAppendingPathComponent:@"dst2"];
  [fm createDirectoryAtPath:dst2 withIntermediateDirectories:YES attributes:nil error:nil];
  CHECK([e start:mr files:want folder:dst2 error:&err]);
  [e testAllowLocalPeersAndConnect:seed.listen_port()];
  CHECK(wait(e, 30, ^BOOL(PBPoll *p) { return p.finished == 1; }));

  }
end:
  [e shutdown];
  [fm removeItemAtPath:tmp error:nil];
  NSLog(@"passed: %@", mode);
} return 0; }
