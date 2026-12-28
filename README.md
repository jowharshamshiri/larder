# larder

HTTP caching (RFC 9111) for a private cache, one that serves a single user: what may be stored and served, and a store in memory with
a limit in bytes. It is no shared cache, such as a proxy's.

```rattle
use larder::{Lookup, Request, Response, Store, Verdict};

let mut store = Store::new(16 << 20);                       // at most 16 MiB
let key = b"https://example.com/";                          // the URL, and whatever else must not be mixed
let get = Request::new(b"GET", &[(b"Accept", b"text/html")]);

let head = Response::new(200, b"OK", &[(b"Cache-Control", b"max-age=60"), (b"ETag", b"\"1\"")]);
store.store(key, &get, &head, b"<p>Hello", 1000, 1001);     // sent at 1000 s, received at 1001 s

if let Lookup::Found { verdict, stored } = store.lookup(key, &get, 1030) {
    if verdict == Verdict::Fresh {
        // Serve stored.status(), stored.fields(), which has its Age, and stored.body().
    } else {
        // Ask the server, with stored.policy().conditions() added to the request. After a 304, call store.freshen;
        // after any other response, store.store.
    }
}
```

## Interface

```rattle
pub type Fields<'a> = &'a [(&'a [u8], &'a [u8])];           // names in any case, and values

pub struct Request<'a>;
impl Request<'a> {
    pub fn new(method: &'a [u8], fields: Fields<'a>) -> Request<'a>;
    pub fn method(&self) -> &'a [u8];
    pub fn fields(&self) -> Fields<'a>;
    pub fn only_if_cached(&self) -> bool;
}

pub struct Response<'a>;                                    // the head, without the body
impl Response<'a> {
    pub fn new(status: u16, reason: &'a [u8], fields: Fields<'a>) -> Response<'a>;
    pub fn status(&self) -> u16;
    pub fn reason(&self) -> &'a [u8];
    pub fn fields(&self) -> Fields<'a>;
}

pub const MAX_FIELDS: usize = 1000;
pub const MAX_NAMES: usize = 64;

pub struct Policy;
impl Policy {
    pub fn new(request: &Request<'_>, response: &Response<'_>, sent: u64, received: u64) -> Option<Policy>;
    pub fn status(&self) -> u16;
    pub fn fields(&self) -> &[(Vec<u8>, Vec<u8>)];
    pub fn lifetime(&self) -> u64;
    pub fn age(&self, now: u64) -> u64;
    pub fn selects(&self, request: &Request<'_>) -> bool;
    pub fn verdict(&self, request: &Request<'_>, now: u64) -> Verdict;
    pub fn conditions(&self) -> Vec<(Vec<u8>, Vec<u8>)>;
    pub fn freshen(&mut self, request: &Request<'_>, response: &Response<'_>, sent: u64, received: u64) -> bool;
}
pub enum Verdict { Fresh, Stale, MustValidate }

pub const ENTRY_COST: usize = 256;
pub const FIELD_COST: usize = 64;

pub struct Store;
impl Store {
    pub fn new(limit: usize) -> Store;
    pub fn limit(&self) -> usize;
    pub fn bytes(&self) -> usize;
    pub fn clear(&mut self);
    pub fn lookup(&mut self, key: &[u8], request: &Request<'_>, now: u64) -> Lookup<'_>;
    pub fn store(&mut self, key: &[u8], request: &Request<'_>, response: &Response<'_>, body: &[u8], sent: u64, received: u64) -> bool;
    pub fn freshen(&mut self, key: &[u8], request: &Request<'_>, response: &Response<'_>, sent: u64, received: u64) -> Option<Stored<'_>>;
    pub fn invalidate(&mut self, key: &[u8]);
}
pub enum Lookup<'a> { Miss, Found { verdict: Verdict, stored: Stored<'a> } }

pub struct Stored<'a>;
impl Stored<'a> {
    pub fn status(&self) -> u16;
    pub fn reason(&self) -> &'a [u8];
    pub fn fields(&self) -> Vec<(&[u8], &[u8])>;
    pub fn body(&self) -> &'a [u8];
    pub fn policy(&self) -> &'a Policy;
}
```

## What each does

**`Policy`** is the rules for one response, without its body, for a caller that has a store of its own. **`Store`** keeps responses by
these rules.

| Function | Gives | Section |
|---|---|---|
| `Policy::new` | `None` if the response may not be stored. It may if it answers a GET, is final and whole (no 206), neither side says no-store, Vary is no `*`, and it has max-age, Expires, `public`, `private` or a status that is cacheable by default | 3 |
| `lifetime` | max-age, else Expires less Date, else a tenth of the time from Last-Modified to Date, else 0. What cannot be read is 0 | 4.2.1, 4.2.2 |
| `age` | The seconds since the server made or validated the response, by Date, Age and the times given | 4.2.3 |
| `selects` | Whether the request is a GET that has what the first one had in the fields that Vary names | 4.1 |
| `verdict` | Whether the request may be served the response now | 4.2, 5.2 |
| `conditions` | If-None-Match and If-Modified-Since, as far as the response has an ETag and a Last-Modified | 4.3.1 |
| `Policy::freshen` | Takes the 304 that answers a request with these conditions. Its fields replace those of the same names, but for Content-Length; the old Age and Date go | 3.2, 4.3.4 |
| `Store::lookup` | The latest response under the key that the request selects, with its present Age | 4 |
| `Store::store` | Stores a response in place of what the request would have found. After a POST or another unsafe request that was no error, it drops all under the key | 3, 4.4 |
| `Store::freshen` | Does the same as `Policy::freshen` for the latest response that the 304 fits, and gives it | 4.3.4 |
| `Store::invalidate` | Drops all under the key. Call it for the URLs of the same origin in Location and Content-Location after an unsafe request, if you want what section 4.4 allows | 4.4 |

| `Verdict` | When | What to do |
|---|---|---|
| `Fresh` | The response is fresh, or as stale as the request's max-stale takes | Serve it |
| `Stale` | It is no longer fresh, or not as fresh as the request's max-age or min-fresh asks | Validate it. If the server cannot be reached, it may be served |
| `MustValidate` | The response or the request says no-cache, or the response says must-revalidate and is no longer fresh | Validate it. If that fails, it may not be served |

- **What `store` drops when it stores nothing.** The response is newer than what the request would have found, so the older one goes even if the
  new one may not be stored or costs more than the limit. It stays if the new one is a 5xx, a 206 or a 304, or if the request says
  no-store. Nothing else is dropped.
- **Which response a 304 is for.** A strong ETag has to be the stored one; a weak one has to be the same but for `W/`. If one of the two has no
  ETag, their Last-Modified have to be the same. A 304 with neither field is for the stored response that the request selects, if there is
  exactly one; if there are several, it updates none.
  When `Store::freshen` gives `None`, send the request again without conditions.
- **Fields that are not stored:** Connection and the fields that it names, Keep-Alive, Proxy-Connection, TE, Transfer-Encoding, Upgrade,
  Proxy-Authenticate, Proxy-Authentication-Info and Proxy-Authorization (section 3.1).
- **Times** are seconds since 1970-01-01 00:00 UTC, which the caller gives. They may come in any order: a time before one that it
  should follow counts as the same time, and sums stop at the largest `u64`.
- **There are no errors.** A header that cannot be read counts as absent or as stale, as RFC 9111 says. After a quote that is never closed,
  commas separate as they do elsewhere, so that a no-store behind it counts.

## Limits

- **What a store counts.** For each response, 256 bytes and the lengths of its key, reason phrase and body. For each header field, 64 bytes and
  the lengths of its name and value. For each name in Vary, 64 bytes, its length and that of the value that the request had. A response with 10
  fields and no Vary costs 896 bytes and its bytes. This is the store's own count, and no measure of what the allocator takes.
- **When it is full,** the least recently used responses leave first. A response that costs more than the whole limit is not stored.
- **A response** with more than 1,000 fields, or more than 64 names in Vary or Connection, is not stored.
- **Time.** A lookup goes over all entries once, and copies no body.

## What is proved

`rack build` checks these claims, with Rattle toolchain 0.27.376.

- **Total:** every function ends, does not panic and stays in bounds, whatever it is given, and does nothing beside its result but allocate.
- **Within the limit:** whatever is done to a `Store`, what it holds costs at most the limit that it was made with. `specs/Costs.antt` defines the
  cost, and it is the count above.

**Only tested:** that the rules are RFC 9111's, by a test or more for each section, named by it; and that the least recently used leaves first.

Rattle is experimental research software: a proof is checked by that toolchain, under the assumptions that the toolchain's proof report
states. A program built with proofs off has only the tests.

## Standard

RFC 9111 (June 2022), for a private cache. Where the RFC leaves a choice, or the can differs:

- `no-cache` and `private` with field names count as if they had none.
- `must-understand` keeps out a status that RFC 9110 does not define. It does not lift a no-store beside it.
- A 304 without ETag and Last-Modified updates the stored response that the request selects even if that has one of them, since servers do
  omit them and the request carried that response's conditions. Section 4.3.4 names only a stored response without. If the
  request selects several, such a 304 updates none.
- A 304 with a strong ETag also updates a stored response that has no ETag, if their Last-Modified are the same. Section 4.3.4 asks for the same
  strong ETag.
- A response without a Date counts as made when it was received. RFC 9110, section 6.6.1, also asks a cache to add that Date to it: larder leaves the
  field to the caller, who has the clock.
- A HEAD is not answered from a stored GET, and does not freshen one (section 4.3.5).
- `Pragma` is not read, neither a response's nor a request's.

## What it does not do

- **Shared caches.** It ignores `s-maxage` and `proxy-revalidate`, and stores `private` responses and those to requests with Authorization. In a cache
  for several users, that gives one user's responses to another.
- **Partial content,** `stale-while-revalidate` and `stale-if-error` (RFC 5861), and writing to disk.
- **Choosing the key.** Whatever must not see each other's responses, such as two sites or two logins, needs different keys.
- **Resolving URLs,** reading a clock, or sending requests.

## Licence

Apache-2.0.
