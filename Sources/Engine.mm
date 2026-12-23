#import "Engine.h"
#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/bencode.hpp>
#include <libtorrent/ip_filter.hpp>
#include <libtorrent/load_torrent.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/peer_info.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/write_resume_data.hpp>
#include <sys/stat.h>
#include <map>
#include <set>

namespace {
struct Entry {
  lt::torrent_handle h; // invalid once finished
  lt::torrent_status st;
  NSString *name = @"", *path = @"";
  NSArray<PBFile *> *files = @[];
  int64_t total = 0;
  int nextLookup = 0; // poll count
  bool magnet = false, done = false, paused = false, finishing = false;
};

NSString *str(std::string const &s) { return [NSString stringWithUTF8String:s.c_str()] ?: @"(unreadable name)"; }

// Hidden and direction-changing characters can disguise "exe.4pm" as "mp4.exe".
NSString *display(std::string const &s) {
  NSMutableCharacterSet *bad = [NSMutableCharacterSet controlCharacterSet];
  [bad formUnionWithCharacterSet:NSCharacterSet.newlineCharacterSet];
  return [[str(s) componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@""];
}

bool risky(NSString *path) {
  static NSSet *ext = [NSSet setWithArray:[@"app pkg mpkg dmg command sh zsh bash csh ksh fish tool terminal workflow action scpt scptd applescript jar jnlp exe msi bat cmd com scr js jse vbs vbe wsf ps1 py pyc pl rb php mobileconfig prefpane kext plugin bundle framework dylib so webloc inetloc fileloc url lnk desktop shortcut saver qlgenerator docm xlsm pptm xpi crx" componentsSeparatedByString:@" "]];
  for (NSString *part in path.pathComponents)
    if ([ext containsObject:part.pathExtension.lowercaseString]) return true;
  return false;
}

std::string keyFor(lt::info_hash_t const &ih) {
  std::string raw = ih.has_v1() ? ih.v1.to_string() : ih.v2.to_string(), hex;
  for (unsigned char c : raw) { char b[3]; snprintf(b, sizeof b, "%02x", c); hex += b; }
  return hex;
}

// Trackers are the only servers a torrent may name. Anything else it could make the app contact is dropped.
void strip(lt::add_torrent_params &p) {
  std::vector<std::string> urls;
  std::vector<int> tiers;
  for (size_t i = 0; i < p.trackers.size(); i++) {
    NSString *scheme = [NSURL URLWithString:str(p.trackers[i])].scheme.lowercaseString;
    if (![@[@"http", @"https", @"udp"] containsObject:scheme ?: @""]) continue;
    urls.push_back(p.trackers[i]);
    tiers.push_back(i < p.tracker_tiers.size() ? p.tracker_tiers[i] : 0);
  }
  p.trackers = std::move(urls);
  p.tracker_tiers = std::move(tiers);
  p.url_seeds.clear();
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  p.http_seeds.clear();
  if (p.ti) { p.ti->clear_trackers(); p.ti->set_web_seeds({}); }
#pragma clang diagnostic pop
  p.dht_nodes.clear();
  p.peers.clear();
}

NSString *whyRefused(lt::torrent_info const &ti) {
  auto const &fs = ti.layout();
  if (fs.num_files() == 0 || fs.total_size() <= 0) return @"That torrent is empty.";
  for (auto i : fs.file_range()) {
    if (fs.file_flags(i) & lt::file_storage::flag_symlink) return @"That torrent contains links to other places on your Mac, so it was refused.";
    if (fs.pad_file_at(i)) continue;
    NSString *path = str(fs.file_path(i));
    if (path.length == 0 || path.isAbsolutePath || [path.pathComponents containsObject:@".."]) return @"That torrent tries to write outside your folder, so it was refused.";
  }
  return nil;
}

NSError *fail(NSString *text) { return [NSError errorWithDomain:@"Pullbox" code:1 userInfo:@{NSLocalizedDescriptionKey: text}]; }
}

@interface PBFile ()
@property NSInteger index; @property NSString *name; @property int64_t size; @property BOOL risky;
@end
@implementation PBFile @end
@interface PBReview () { @public lt::add_torrent_params params; }
@property NSString *key, *name; @property NSArray<PBFile *> *files; @property NSInteger trackers;
@end
@implementation PBReview @end
@interface PBItem ()
@property NSString *key, *name, *path; @property int64_t total, completed; @property NSInteger rate, peers;
@property PBState state; @property NSString *error; @property NSArray<PBFile *> *files;
@end
@implementation PBItem @end
@interface PBPoll ()
@property NSArray<PBItem *> *items; @property NSArray<PBReview *> *reviews; @property NSArray<NSString *> *problems; @property NSInteger finished;
@end
@implementation PBPoll @end

@implementation PBEngine {
  std::unique_ptr<lt::session> _ses;
  std::map<std::string, Entry> _entries;
  std::set<std::string> _reviewing;
  NSString *_dir;
  NSMutableArray<NSString *> *_problems;
  BOOL _allowed, _locked, _allowLocal, _dhtReady;
  int _ticks;
}

- (instancetype)initWithStateDirectory:(NSString *)dir {
  if (!(self = [super init])) return nil;
  _dir = dir;
  _problems = [NSMutableArray array];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:nil];

  // Homebrew's certificate folder is outside the sandbox, so check https trackers against the Mac's own list.
  setenv("SSL_CERT_FILE", "/etc/ssl/cert.pem", 1);

  using sp = lt::settings_pack;
  sp s;
  s.set_int(sp::alert_mask, lt::alert_category::status | lt::alert_category::error | lt::alert_category::storage | lt::alert_category::dht
#ifdef PB_TEST
    | lt::alert_category::tracker
#endif
  );
  s.set_int(sp::in_enc_policy, sp::pe_forced);
  s.set_int(sp::out_enc_policy, sp::pe_forced);
  s.set_int(sp::allowed_enc_level, sp::pe_rc4);
  s.set_bool(sp::anonymous_mode, true);
  s.set_str(sp::user_agent, "");
  s.set_str(sp::handshake_client_version, "");
  s.set_str(sp::peer_fingerprint, "");
  // No announcing on the local network and no opening ports on the router.
  s.set_bool(sp::enable_lsd, false);
  s.set_bool(sp::enable_upnp, false);
  s.set_bool(sp::enable_natpmp, false);
  s.set_bool(sp::dht_privacy_lookups, true);
  s.set_str(sp::dht_bootstrap_nodes, "dht.libtorrent.org:25401,router.bittorrent.com:6881,dht.transmissionbt.com:6881,router.utorrent.com:6881");
  s.set_int(sp::connections_limit, 200);
  // Offline until -setAllowed:interface:.
  s.set_bool(sp::enable_dht, false);
  s.set_str(sp::listen_interfaces, "");
  _ses = std::make_unique<lt::session>(lt::session_params(s));
  _ses->pause();
  [self applyFilter];
  [self load];
  return self;
}

// Peers come from strangers, so never let one point us at the local network.
- (void)applyFilter {
  lt::ip_filter f;
  auto block = [&](char const *a, char const *b) { f.add_rule(lt::make_address(a), lt::make_address(b), lt::ip_filter::blocked); };
  if (!_allowLocal) {
    block("0.0.0.0", "0.255.255.255"); block("10.0.0.0", "10.255.255.255"); block("100.64.0.0", "100.127.255.255");
    block("127.0.0.0", "127.255.255.255"); block("169.254.0.0", "169.254.255.255"); block("172.16.0.0", "172.31.255.255");
    block("192.168.0.0", "192.168.255.255"); block("224.0.0.0", "255.255.255.255");
    block("::", "1fff:ffff:ffff:ffff:ffff:ffff:ffff:ffff"); // only global 2000::/3 is left
    block("4000::", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff");
  }
  // libtorrent can only pin IPv4 sockets to an interface on macOS, so a VPN lock means no IPv6 peers.
  if (_locked) block("::", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff");
  _ses->set_ip_filter(f);
}

- (void)setAllowed:(BOOL)allowed interface:(NSString *)name {
  using sp = lt::settings_pack;
  if (!allowed) _ses->pause();
  bool back = allowed && !_allowed;
  _allowed = allowed;
  _dhtReady = _dhtReady && allowed;
  _locked = name != nil;
  [self applyFilter];
  std::string dev = name ? name.UTF8String : "";
  sp s;
  s.set_str(sp::outgoing_interfaces, dev);
  s.set_str(sp::listen_interfaces, !allowed ? "" : name ? dev + ":0" : "0.0.0.0:0,[::]:0");
  s.set_bool(sp::enable_dht, allowed);
  _ses->apply_settings(s);
  if (allowed) _ses->resume();
  // Trackers that failed while offline would otherwise wait out a delay first.
  if (back) for (auto &[k, e] : _entries) if (e.h.is_valid() && !e.paused) e.h.force_reannounce(0, -1, lt::torrent_handle::ignore_min_interval);
}

- (void)setDownloadLimit:(int)down uploadLimit:(int)up {
  lt::settings_pack s;
  s.set_int(lt::settings_pack::download_rate_limit, down);
  s.set_int(lt::settings_pack::upload_rate_limit, up);
  _ses->apply_settings(s);
}

- (NSString *)file:(std::string const &)key ext:(NSString *)ext { return [_dir stringByAppendingPathComponent:[str(key) stringByAppendingPathExtension:ext]]; }

- (void)write:(NSData *)data key:(std::string const &)key ext:(NSString *)ext {
  NSError *e;
  NSString *path = [self file:key ext:ext];
  if (![data writeToFile:path options:NSDataWritingAtomic error:&e]) { [_problems addObject:[@"Could not save progress: " stringByAppendingString:e.localizedDescription]]; return; }
  chmod(path.fileSystemRepresentation, 0600);
}

- (NSArray<PBFile *> *)filesIn:(lt::torrent_info const &)ti priorities:(std::vector<lt::download_priority_t> const &)prio {
  NSMutableArray *out = [NSMutableArray array];
  auto const &fs = ti.layout();
  for (auto i : fs.file_range()) {
    if (fs.pad_file_at(i)) continue;
    size_t n = size_t(int(i));
    if (n < prio.size() && prio[n] == lt::dont_download) continue;
    PBFile *f = [PBFile new];
    f.index = int(i);
    std::string path = fs.file_path(i);
    // The folder name is already the title, so show paths below it.
    size_t slash = path.find('/');
    f.name = display(slash == std::string::npos ? path : path.substr(slash + 1));
    f.size = fs.file_size(i);
    f.risky = risky(display(path)) || (fs.file_flags(i) & lt::file_storage::flag_executable);
    [out addObject:f];
  }
  return out;
}

- (void)describe:(Entry &)e params:(lt::add_torrent_params const &)p {
  e.name = display(p.ti->name());
  std::string first = p.ti->layout().file_path(lt::file_index_t{0});
  e.path = [str(p.save_path) stringByAppendingPathComponent:str(first.substr(0, first.find('/')))];
  e.files = [self filesIn:*p.ti priorities:p.file_priorities];
  e.total = 0;
  for (PBFile *f in e.files) e.total += f.size;
}

- (PBReview *)review:(lt::add_torrent_params)p error:(NSError **)error {
  NSString *why = whyRefused(*p.ti);
  std::string key = keyFor(p.ti->info_hashes());
  if (!why && (_entries.count(key) || _reviewing.count(key))) why = @"That torrent is already in your list.";
  if (why) { if (error) *error = fail(why); return nil; }
  PBReview *r = [PBReview new];
  r.key = str(key);
  r.name = display(p.ti->name());
  r.files = [self filesIn:*p.ti priorities:{}];
  r.trackers = NSInteger(p.trackers.size());
  r->params = std::move(p);
  _reviewing.insert(key);
  return r;
}

- (PBReview *)reviewTorrent:(NSData *)data error:(NSError **)error {
  lt::error_code ec;
  auto p = lt::load_torrent_buffer({static_cast<char const *>(data.bytes), std::ptrdiff_t(data.length)}, ec, lt::load_torrent_limits{});
  if (ec || !p.ti) { if (error) *error = fail(@"That is not a valid torrent file."); return nil; }
  strip(p);
  return [self review:std::move(p) error:error];
}

- (void)discard:(PBReview *)r { _reviewing.erase(r.key.UTF8String); }

- (BOOL)addMagnet:(NSString *)uri error:(NSError **)error {
  lt::error_code ec;
  auto p = lt::parse_magnet_uri(uri.UTF8String, ec);
  if (ec) { if (error) *error = fail(@"That magnet link is not valid. Check it and paste it again."); return NO; }
  std::string key = keyFor(p.info_hashes);
  if (_entries.count(key) || _reviewing.count(key)) { if (error) *error = fail(@"That torrent is already in your list."); return NO; }
  Entry e;
  e.magnet = true;
  strip(p);
  e.name = p.name.empty() ? @"Magnet link" : display(p.name);
  p.save_path = _dir.fileSystemRepresentation; // only the file list is fetched here, never content
  p.file_priorities.clear();
  p.flags = lt::torrent_flags::update_subscribe | lt::torrent_flags::apply_ip_filter | lt::torrent_flags::duplicate_is_error | lt::torrent_flags::default_dont_download;
  e.h = _ses->add_torrent(std::move(p), ec);
  if (ec) { if (error) *error = fail(str(ec.message())); return NO; }
  _entries[key] = e;
  [self write:[uri dataUsingEncoding:NSUTF8StringEncoding] key:key ext:@"magnet"];
  return YES;
}

- (BOOL)start:(PBReview *)r files:(NSIndexSet *)wanted folder:(NSString *)folder error:(NSError **)error {
  lt::add_torrent_params p = r->params;
  p.save_path = folder.fileSystemRepresentation;
  p.part_file_dir = _dir.fileSystemRepresentation;
  p.file_priorities.clear();
  for (auto i : p.ti->layout().file_range())
    p.file_priorities.push_back([wanted containsIndex:NSUInteger(int(i))] || p.ti->layout().pad_file_at(i) ? lt::default_priority : lt::dont_download);
  Entry e;
  [self describe:e params:p];
  struct stat sb;
  if (lstat(e.path.fileSystemRepresentation, &sb) == 0) { // would overwrite the user's own file
    if (error) *error = fail([NSString stringWithFormat:@"“%@” already exists in that folder. Move or rename it first.", e.path.lastPathComponent]);
    return NO;
  }
  p.flags = lt::torrent_flags::update_subscribe | lt::torrent_flags::apply_ip_filter | lt::torrent_flags::duplicate_is_error;
  lt::error_code ec;
  e.h = _ses->add_torrent(std::move(p), ec);
  if (ec) { if (error) *error = fail(str(ec.message())); return NO; }
  e.h.save_resume_data(lt::torrent_handle::save_info_dict);
  _entries[r.key.UTF8String] = e;
  [self discard:r];
  return YES;
}

- (void)load {
  for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:_dir error:nil]) {
    NSString *path = [_dir stringByAppendingPathComponent:f];
    if ([f.pathExtension isEqual:@"magnet"]) {
      NSString *uri = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
      if (uri) [self addMagnet:uri error:nil];
    }
    if (![f.pathExtension isEqual:@"resume"]) continue;
    NSData *d = [NSData dataWithContentsOfFile:path];
    lt::span<char const> buf{static_cast<char const *>(d.bytes), std::ptrdiff_t(d.length)};
    lt::error_code ec;
    auto p = lt::read_resume_data(buf, ec, lt::load_torrent_limits{});
    if (ec || !p.ti || whyRefused(*p.ti)) { [_problems addObject:@"One download could not be restored. Its files are still in your folder."]; continue; }
    lt::bdecode_node root = lt::bdecode(buf, ec);
    strip(p);
    Entry e;
    e.done = root.dict_find_int_value("pb-done");
    e.paused = root.dict_find_int_value("pb-paused");
    [self describe:e params:p];
    std::string key = keyFor(p.ti->info_hashes());
    if (!e.done) {
      p.part_file_dir = _dir.fileSystemRepresentation;
      p.flags = lt::torrent_flags::update_subscribe | lt::torrent_flags::apply_ip_filter | lt::torrent_flags::duplicate_is_error;
      if (e.paused) p.flags |= lt::torrent_flags::paused;
      e.h = _ses->add_torrent(std::move(p), ec);
      if (ec) { [_problems addObject:str(ec.message())]; continue; }
    }
    _entries[key] = e;
  }
}

- (void)pause:(NSString *)key {
  auto it = _entries.find(key.UTF8String);
  if (it == _entries.end() || !it->second.h.is_valid()) return;
  it->second.paused = true;
  it->second.h.pause();
  if (!it->second.magnet) it->second.h.save_resume_data(lt::torrent_handle::save_info_dict);
}

- (void)resume:(NSString *)key {
  auto it = _entries.find(key.UTF8String);
  if (it == _entries.end() || !it->second.h.is_valid()) return;
  it->second.paused = false;
  it->second.h.clear_error();
  it->second.h.resume();
  if (!it->second.magnet) it->second.h.save_resume_data(lt::torrent_handle::save_info_dict);
}

- (void)forget:(std::string const &)key {
  for (NSString *ext in @[@"resume", @"magnet"]) [NSFileManager.defaultManager removeItemAtPath:[self file:key ext:ext] error:nil];
  _entries.erase(key);
}

- (void)remove:(NSString *)k {
  std::string key = k.UTF8String;
  auto it = _entries.find(key);
  if (it == _entries.end()) return;
  if (it->second.h.is_valid()) _ses->remove_torrent(it->second.h, lt::session::delete_partfile);
  [self forget:key];
}

- (std::map<std::string, Entry>::iterator)find:(lt::torrent_handle const &)h {
  return std::find_if(_entries.begin(), _entries.end(), [&](auto const &kv) { return kv.second.h == h; });
}

// Reached by alert, or by state after a restart that followed the last piece.
- (void)finish:(Entry &)e {
  if (e.magnet || e.finishing) return;
  e.finishing = true;
  e.h.pause();
  e.h.save_resume_data(lt::torrent_handle::save_info_dict | lt::torrent_handle::flush_disk_cache);
}

// Returns YES when this save completed a download.
- (BOOL)saved:(lt::save_resume_data_alert *)a {
  auto it = [self find:a->handle];
  if (it == _entries.end() || it->second.magnet) return NO;
  Entry &e = it->second;
  lt::entry r = lt::write_resume_data(a->params);
  r["pb-done"] = int(e.finishing);
  r["pb-paused"] = int(e.paused);
  std::vector<char> buf;
  lt::bencode(std::back_inserter(buf), r);
  [self write:[NSData dataWithBytes:buf.data() length:buf.size()] key:it->first ext:@"resume"];
  if (!e.finishing) return NO;
  // Out of the session entirely: a finished torrent can no longer talk to anyone.
  _ses->remove_torrent(e.h, lt::session::delete_partfile);
  e.h = {};
  e.done = true;
  auto const &fs = a->params.ti->layout();
  for (PBFile *f in e.files) {
    std::string path = fs.file_path(lt::file_index_t{int(f.index)}, a->params.save_path);
    struct stat sb;
    if (lstat(path.c_str(), &sb) == 0 && S_ISREG(sb.st_mode)) chmod(path.c_str(), sb.st_mode & 0666);
  }
  return YES;
}

- (PBReview *)gotMetadata:(lt::torrent_handle const &)h {
  auto it = [self find:h];
  auto ti = h.torrent_file();
  if (it == _entries.end() || !it->second.magnet || !ti) return nil;
  lt::add_torrent_params p;
  p.ti = std::make_shared<lt::torrent_info>(*ti);
  for (auto const &t : h.trackers()) { p.trackers.push_back(t.url); p.tracker_tiers.push_back(t.tier); }
  strip(p);
  // Keep the peers already found.
  std::vector<lt::peer_info> peers;
  h.get_peer_info(peers);
  for (auto const &x : peers) if (!(x.flags & lt::peer_info::connecting) && (x.flags & lt::peer_info::local_connection)) p.peers.push_back(x.ip);
  _ses->remove_torrent(h);
  [self forget:std::string(it->first)];
  NSError *err;
  PBReview *r = [self review:std::move(p) error:&err];
  if (!r) [_problems addObject:err.localizedDescription];
  return r;
}

- (PBPoll *)poll {
  PBPoll *out = [PBPoll new];
  NSMutableArray *reviews = [NSMutableArray array], *items = [NSMutableArray array];
  std::vector<lt::alert *> alerts;
  _ses->pop_alerts(&alerts);
  for (lt::alert *a : alerts) {
#ifdef PB_TEST
    if (lt::alert_cast<lt::tracker_error_alert>(a) || lt::alert_cast<lt::tracker_reply_alert>(a)) NSLog(@"tracker: %s", a->message().c_str());
#endif
    if (auto *u = lt::alert_cast<lt::state_update_alert>(a)) {
      for (auto const &s : u->status) { auto it = [self find:s.handle]; if (it == _entries.end()) continue; it->second.st = s; if (s.is_finished) [self finish:it->second]; }
    } else if (auto *m = lt::alert_cast<lt::metadata_received_alert>(a)) {
      if (PBReview *r = [self gotMetadata:m->handle]) [reviews addObject:r];
    } else if (auto *f = lt::alert_cast<lt::torrent_finished_alert>(a)) {
      auto it = [self find:f->handle];
      if (it != _entries.end()) [self finish:it->second];
    } else if (lt::alert_cast<lt::dht_bootstrap_alert>(a)) {
      _dhtReady = _allowed;
      for (auto &[k, e] : _entries) e.nextLookup = 0;
    } else if (auto *s = lt::alert_cast<lt::save_resume_data_alert>(a)) {
      if ([self saved:s]) out.finished++;
    }
  }
  _ticks++;
  // libtorrent's own first lookup can be 15 minutes away when a torrent was added before DHT was up.
  if (_dhtReady)
    for (auto &[k, e] : _entries)
      if (e.h.is_valid() && !e.paused && !e.finishing && e.st.num_peers == 0 && _ticks >= e.nextLookup) { e.h.force_dht_announce(); e.nextLookup = _ticks + 10; }
  if (_ticks % 30 == 0)
    for (auto &[k, e] : _entries) if (e.h.is_valid() && !e.magnet && e.st.need_save_resume) e.h.save_resume_data(lt::torrent_handle::save_info_dict);
  _ses->post_torrent_updates();

  for (auto const &[k, e] : _entries) {
    PBItem *i = [PBItem new];
    i.key = str(k); i.name = e.name; i.path = e.path; i.files = e.files; i.total = e.total;
    i.completed = e.done ? e.total : MIN(e.st.total_wanted_done, e.total);
    i.rate = _allowed && !e.done && !e.paused ? e.st.download_payload_rate : 0;
    i.peers = e.st.num_peers;
    using ts = lt::torrent_status;
    if (e.done) i.state = PBStateDone;
    else if (e.st.errc) { i.state = PBStateFailed; i.error = str(e.st.errc.message()); }
    else if (e.paused) i.state = PBStatePaused;
    else if (!_allowed) i.state = PBStateBlocked;
    else if (e.finishing || e.st.state == ts::checking_files || e.st.state == ts::checking_resume_data) i.state = PBStateChecking;
    else i.state = e.magnet || e.st.num_peers == 0 ? PBStateFinding : PBStateDownloading;
    [items addObject:i];
  }
  out.items = items; out.reviews = reviews; out.problems = _problems.copy;
  [_problems removeAllObjects];
  return out;
}

- (void)shutdown {
  _ses->pause();
  int waiting = 0;
  for (auto &[k, e] : _entries) if (e.h.is_valid() && !e.magnet) { e.h.save_resume_data(lt::torrent_handle::save_info_dict | lt::torrent_handle::flush_disk_cache); waiting++; }
  auto end = lt::clock_type::now() + lt::seconds(5);
  while (waiting > 0 && lt::clock_type::now() < end) {
    if (!_ses->wait_for_alert(lt::milliseconds(500))) continue;
    std::vector<lt::alert *> alerts;
    _ses->pop_alerts(&alerts);
    for (auto *a : alerts) {
      if (auto *s = lt::alert_cast<lt::save_resume_data_alert>(a)) { [self saved:s]; waiting--; }
      else if (lt::alert_cast<lt::save_resume_data_failed_alert>(a)) waiting--;
    }
  }
}

#ifdef PB_TEST
- (void)testAllowLocalPeersAndConnect:(int)port {
  _allowLocal = YES;
  [self applyFilter];
  if (!port) return;
  for (auto &[k, e] : _entries) if (e.h.is_valid()) e.h.connect_peer({lt::make_address("127.0.0.1"), (unsigned short)port});
}
- (NSString *)testSettings {
  auto s = _ses->get_settings();
  using sp = lt::settings_pack;
  return [NSString stringWithFormat:@"enc=%d/%d/%d lsd=%d upnp=%d natpmp=%d anon=%d dht=%d listen=%s out=%s port=%d paused=%d", s.get_int(sp::in_enc_policy), s.get_int(sp::out_enc_policy), s.get_int(sp::allowed_enc_level), s.get_bool(sp::enable_lsd), s.get_bool(sp::enable_upnp), s.get_bool(sp::enable_natpmp), s.get_bool(sp::anonymous_mode), s.get_bool(sp::enable_dht), s.get_str(sp::listen_interfaces).c_str(), s.get_str(sp::outgoing_interfaces).c_str(), _ses->listen_port(), _ses->is_paused()];
}
#endif
@end
