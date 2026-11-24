"""The new-site form and its submission. Handler bodies; the Portal class delegates here."""
import os
import re
from portal_core import DATA, DBINIT_RE, DOMAIN_RE, PACKAGE_RE, REF_RE, REPO_RE, RID_RE, SITE_RE, TOKEN_RE, esc, load, page

GROUPS = (
    ("files", "A site made of files",
     "Nothing of yours runs on the server. A frontend (React, Vue, Astro…) is built beforehand and shipped as its output, for example dist/."),
    ("wordpress", "WordPress", ""),
    ("apps", "An app with its own server code",
     "Your code runs on the server. Analytics: you add one line to your app. If the app has a frontend, build it beforehand and ship the output, for example dist/."),
)
ORDER = ("lamp", "php-app", "node-app", "pern", "mern", "django", "python-app")
NAME_MSG = "Use lowercase letters, digits and hyphens, starting with a letter, like my-site."
STYLE = """<style>
.nf{display:flex;flex-direction:column;gap:20px}.nstep{display:flex;align-items:center;gap:10px}
.nstep i{font-style:normal;width:26px;height:26px;border-radius:99px;background:var(--okbg);color:var(--ok);display:flex;align-items:center;justify-content:center;font-size:13px;font-weight:700;flex:none}
fieldset.grp{border:0;margin:0;padding:0;min-width:0;display:flex;flex-direction:column;gap:8px}fieldset.grp legend{padding:0;font-weight:600;font-size:14px}
.nf .tpl{display:flex;align-items:flex-start;gap:10px;min-width:0}.nf .tpl:hover{background:var(--soft)}.nf .tpl input{margin:3px 0 0;flex:none;width:16px;height:16px}
.nf .tpl:has(input:focus-visible){outline:3px solid var(--acc);outline-offset:2px}.nf .tpl b{display:block;font-weight:600}
.nf .tpl .what{display:block;margin-top:2px}.nf .tpl .stack{display:block;margin-top:4px;font-size:12px;color:var(--mute)}
.help{font-size:12px;color:var(--mute);margin:0}.nf div.f{display:flex;flex-direction:column;gap:4px;min-width:0;font-weight:600}.nf div.f small,.nf label.f small{font-weight:400;font-size:12px;color:var(--mute)}
.nf div.f.pane-db{display:none}.nf .f .err{font-size:12px}.nf .row2{display:flex;flex-wrap:wrap;gap:12px 20px;align-items:flex-start}.nf .row2>*{flex:1 1 260px;max-width:420px}
.addr{margin-top:4px;min-height:44px;display:flex;align-items:center;padding:0 12px;border-radius:10px;background:var(--soft);border:1px solid var(--line);overflow-wrap:anywhere}
.nf .pane-own{display:none}.nf:has(#addr-own:checked) .pane-own{display:flex}.nf:has(#addr-own:checked) .pane-under{display:none}
.nf .pane-own,.nf .pane-under{flex-direction:column;gap:12px}.nf .under{display:flex;flex-wrap:wrap;gap:8px;align-items:center}.nf .under input{flex:1 1 160px;max-width:260px}
.nf .pane-own select{max-width:420px}.nf .under select{flex:1 1 200px;width:auto;max-width:320px;min-width:0}
.decision{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px 24px;padding:14px 20px;border:1px solid var(--line);border-radius:16px;background:var(--soft)}
.decision>p{flex:1 1 320px;min-width:0}.decision .actions{margin:0;flex:1 1 220px}
</style>"""


LABEL_RE = re.compile(r"^[a-z0-9]([a-z0-9-]*[a-z0-9])?$")


def usable_envs(conf, who):
    """The environments this person may create sites in (installers: all). Without any in the settings: one made of base_domain."""
    envs = conf.get("environments") or []
    if not envs:
        return [{"name": "", "displayName": "", "primary": conf.get("base_domain", ""), "aliases": [], "groups": [], "default": True}] if conf.get("base_domain") else []
    return [e for e in envs if who.get("admin") or not e.get("groups") or set(e["groups"]) & set(who.get("groups") or [])]


def domains_of(e):
    return [e["primary"]] + list(e.get("aliases") or [])


def split_domain(domain, envs):
    """(label, base domain) when the domain is one name under an environment's domain, else None."""
    for e in envs:
        for d in domains_of(e):
            label = domain[:-len(d) - 1] if domain.endswith("." + d) else None
            if label and LABEL_RE.match(label):
                return label, d
    return None


def _field(fid, label, control, help_text, err, optional=False, cls=""):
    """One text field: label, input, then the error (red, linked to the input) or the help line."""
    opt = " <small>Optional</small>" if optional else ""
    msg = (f'<small id="{fid}-msg" class="err">{esc(err)}</small>' if err else (f'<small id="{fid}-msg">{help_text}</small>' if help_text else ""))
    return f'<div class="f {cls}"><label for="{fid}">{esc(label)}{opt}</label>{control(fid, bool(err))}{msg}</div>'


def _input(typ, name, value="", placeholder="", extra=""):
    def build(fid, bad):
        inv = ' aria-invalid="true"' if bad else ""
        v = f' value="{esc(value)}"' if typ != "password" else ' autocomplete="off"'
        return f'<input id="{fid}" type="{typ}" name="{name}"{v} placeholder="{esc(placeholder)}" aria-describedby="{fid}-msg"{inv}{extra}>'
    return build


def _address(envs, v, name, at, domain):
    """Address choice for several domains or environments: a name under one of the offered domains, or a domain of one's own."""
    own = v.get("addr") == "own" or bool(domain and not split_domain(domain, envs) and v.get("addr") != "under")
    hit = split_domain(domain, envs) if domain else None
    sub = v.get("subdomain", hit[0] if hit and v.get("addr") != "own" else "")
    base = v.get("domain_base") or (hit[1] if hit else "")
    multi = len(envs) > 1
    groups = ""
    for e in envs:
        tag = f' &middot; {esc(e.get("displayName") or e["name"])}' if multi else ""
        opts = "".join(f'<option value="{esc(d)}"{" selected" if d == base else ""}>.{esc(d)}{tag}</option>' for d in domains_of(e))
        groups += f'<optgroup label="{esc(e.get("displayName") or e["name"])}">{opts}</optgroup>' if multi else opts
    own_env = v.get("environment") or ""
    env_opts = "".join(f'<option value="{esc(e["name"])}"{" selected" if e["name"] == own_env else ""}>{esc(e.get("displayName") or e["name"])}</option>' for e in envs)
    env_f = (f'<div class="f"><label for="environment">Environment</label><select id="environment" name="environment" aria-describedby="environment-msg">{env_opts}</select>'
             f'<small id="environment-msg">{esc(at["environment"]) if at.get("environment") else "Decides the certificate, backup retention and data residency."}</small></div>'
             if multi else f'<input type="hidden" name="environment" value="{esc(envs[0]["name"])}">')
    sub_err = at.get("subdomain") or at.get("domain_base")
    sub_msg = (f'<small id="subdomain-msg" class="err">{esc(sub_err)}</small>' if sub_err
               else '<small id="subdomain-msg">Empty: the name. One word of lowercase letters, digits and hyphens.</small>')
    bad = ' aria-invalid="true"' if sub_err else ""
    return (f'<div class="tabs" role="radiogroup" aria-label="Which address"><label><input type="radio" id="addr-under" name="addr" value="under"{"" if own else " checked"}>A name under our domains</label>'
            f'<label><input type="radio" id="addr-own" name="addr" value="own"{" checked" if own else ""}>Use my own domain</label></div>'
            f'<div class="pane-under"><div class="f"><label for="subdomain">Address</label><div class="under">'
            f'<input id="subdomain" type="text" name="subdomain" value="{esc(sub)}" placeholder="{esc(name or "my-site")}" aria-describedby="subdomain-msg"{bad}>'
            f'<select id="domain_base" name="domain_base" aria-label="Domain">{groups}</select></div>{sub_msg}</div></div>'
            f'<div class="pane-own">'
            + _field("domain", "Your domain", _input("text", "domain", domain if own else "", "www.example.org"),
                     "Point your domain at this site&rsquo;s public address; it gets its own certificate.", at.get("domain"))
            + env_f + "</div>")


def new(h, who, error="", values=None, query=None):
    """error: a message, or a list of (field id, message) from create(). Each shows at its field and in the summary."""
    v = values or {}
    if not values and query and query.get("from"):
        # Back from a failed or refused request: its settings, without secrets.
        rid = query["from"][0]
        r = load(os.path.join(DATA, "requests", f"{rid}.json"), None) if RID_RE.fullmatch(rid) else None
        if r and r.get("kind") == "create" and (who["admin"] or r.get("user") == who["user"]):
            src = r.get("source") or {}
            v = {"template": r.get("template"), "name": r.get("site"), "domain": r.get("domain"), "public": r.get("public"), "environment": r.get("environment", ""),
                 "repo": src.get("repo", ""), "ref": src.get("ref", "main"), "mode": "package" if src.get("upload") else "git",
                 "dbInit": r.get("dbInit", "")}
    errors = [(None, error)] if isinstance(error, str) and error else list(error or [])
    at = {fid: msg for fid, msg in errors if fid}
    envs = usable_envs(h.server.conf, who)
    base = envs[0]["primary"] if envs else h.server.conf.get("base_domain", "")
    simple = len(envs) <= 1 and not (envs and envs[0].get("aliases"))
    tpls = h.server.conf.get("templates", [])

    def has_db(t):
        return t.get("database") not in (None, "", "none")

    def card(t):
        checked = " checked" if v.get("template") == t["name"] else ""
        mark = " data-wp" if t.get("app") == "wordpress" else (" data-db" if has_db(t) else "")
        what = f"For {t['hint']}." if t.get("hint") else t.get("summary", "")
        stack = f'<span class="stack">{esc(t["summary"])}</span>' if t.get("hint") and t.get("summary") else ""
        return (f'<label class="tpl"><input type="radio" id="t-{esc(t["name"])}" name="template" value="{esc(t["name"])}"{checked}{mark} required>'
                f'<span><b>{esc(t.get("label") or t["name"])}</b><span class="what">{esc(what)}</span>{stack}</span></label>')

    def group_of(t):
        if t.get("app") == "wordpress":
            return "wordpress"
        return "files" if t.get("group") == "sites" else "apps"

    cards = ""
    for gid, head, sub in GROUPS:
        items = sorted((t for t in tpls if group_of(t) == gid), key=lambda t: ORDER.index(t["name"]) if t["name"] in ORDER else len(ORDER))
        if items:
            cards += (f'<fieldset class="grp"><legend>{esc(head)}</legend>{f"<p class=help>{esc(sub)}</p>" if sub else ""}'
                      f'<div class="tpls">{"".join(card(t) for t in items)}</div></fieldset>')
    tpl_err = f'<p id="template-msg" class="err">{esc(at["template"])}</p>' if "template" in at else ""

    name = v.get("name") or ""
    domain = v.get("domain") or ""
    valid = bool(SITE_RE.match(name))
    shown = domain if domain else (f"{name}.{base}" if valid else (f"my-site.{base}" if not name else ""))
    addr = f'<span class="mono">{esc(shown)}</span>' if shown else '<span class="src">Shown once the name is valid</span>'
    public = " checked" if v.get("public") else ""
    package = v.get("mode") == "package"
    again = ("<p class='help'>Secrets and packages are not kept: give the access token or the package again.</p>" if v.get("name") and not errors else "")
    if errors:
        n = len(errors)
        items = "".join(f'<li><a href="#{esc(fid)}">{esc(msg)}</a></li>' if fid else f"<li>{esc(msg)}</li>" for fid, msg in errors)
        summary = (f'<section class="errsum" role="alert" aria-labelledby="errh"><h2 id="errh">That did not work. {n} thing{"" if n == 1 else "s"} to fix.</h2>'
                   f'<ul>{items}</ul></section>')
    else:
        summary = ""

    name_f = _field("name", "Name", _input("text", "name", name, "my-site", ' required pattern="[a-z][a-z0-9-]{0,30}"'),
                    "Lowercase letters, digits and hyphens, at most 31 characters.", at.get("name"))
    domain_f = _field("domain", "Own address", _input("text", "domain", domain, f"my-site.{base}"),
                      f"Leave it empty to use the name followed by .{esc(base)}.", at.get("domain"), optional=True)
    preview = f'<div><div class="src">Address</div><div class="addr">{addr}</div></div>'
    if not simple:
        domain_f = _address(envs, v, name, at, domain)
        preview = ""
    repo_f = _field("repo", "Repository", _input("text", "repo", v.get("repo", ""), "https://codeberg.org/you/site.git"), "", at.get("repo"), cls="all")
    ref_f = _field("ref", "Branch", _input("text", "ref", v.get("ref", "main"), "main"), "", None)
    token_f = _field("token", "Access token", _input("password", "token"),
                     "Only for a private repository. Use a read-only deploy token. It is stored and never shown again.", at.get("token"), optional=True)
    pkg_err = f'<small id="package-msg" class="err">{esc(at["package"])}</small>' if "package" in at else ""
    pkg_bad = ' aria-invalid="true"' if pkg_err else ""
    db_f = _field("dbinit", "Database schema file", _input("text", "dbInit", v.get("dbInit", ""), "schema.sql"),
                  "A .sql file in your site that creates the tables (for MongoDB, a .js file). It is loaded once, with the first release, while the database is still empty.",
                  at.get("dbinit"), optional=True, cls="pane-db")

    body = f"""{STYLE}<div><h1><b>New site.</b> Bring finished files or an app with its dependencies.</h1>
<p class="sub">webhost is where you deploy, not where you develop. Nothing is built here.</p></div>{summary}
<form method="post" action="/new" enctype="multipart/form-data" class="nf">
<input type="hidden" name="csrf" value="{who['csrf']}">
<section class="card" aria-labelledby="s1" id="template" tabindex="-1"><div class="nstep"><i aria-hidden="true">1</i><h2 id="s1">What kind of site</h2></div>{cards}{tpl_err}</section>
<section class="card" aria-labelledby="s2"><div class="nstep"><i aria-hidden="true">2</i><h2 id="s2">Name and address</h2></div>
<div class="row2">{name_f}{preview}</div>
{domain_f}
<label class="tick box"><input type="checkbox" name="public" value="1"{public}><span><b>Public on the internet</b><span class="small mute" style="display:block">Anyone on the internet can reach the site. Leave it off to allow only your own networks.</span></span></label></section>
<section class="card" aria-labelledby="s3"><div class="nstep"><i aria-hidden="true">3</i><h2 id="s3">Content</h2></div>
<p class="pane-wp small mute">WordPress needs neither a repository nor a package. You add content in WordPress itself.</p>
<div class="pane-src">
<div class="tabs" role="radiogroup" aria-label="Where the content comes from"><label><input type="radio" id="mode-git" name="mode" value="git"{'' if package else ' checked'}>Git repository</label><label><input type="radio" id="mode-package" name="mode" value="package"{' checked' if package else ''}>Uploaded package</label></div>
<div class="pane-git"><p class="help">A repository with the finished files. Nothing is built here.</p><div class="fields">{repo_f}{ref_f}{token_f}</div></div>
<div class="pane-pkg drop"><label for="package">Choose a package</label><small>A .zip, .tgz or .tar.gz with the finished files.</small><input id="package" type="file" name="package" accept=".zip,.tgz,.tar.gz" aria-describedby="package-msg"{pkg_bad}>{pkg_err}</div>
{db_f}
</div>{again}</section>
<div class="decision"><p>Takes two to three minutes. webhost checks your content before it goes live.<span class="src" style="display:block">You can follow each step on the next page.</span></p>
<div class="actions"><a class="btn ghost" href="/">Cancel</a><button class="btn" type="submit">Create site</button></div></div>
</form>"""
    h.send(400 if errors else 200, page("New site", who["user"], body, crumbs=[("Sites", "/"), ("New site", None)], admin=who.get("admin")))


def create(h, who, fields, files):
    conf = h.server.conf
    tpl = {t["name"]: t for t in conf.get("templates", [])}.get(fields.get("template", ""))
    name = fields.get("name", "")
    envs = usable_envs(conf, who)
    simple = len(envs) <= 1 and not (envs and envs[0].get("aliases"))
    addr_err, environment = None, envs[0]["name"] if len(envs) == 1 else ""
    if simple:
        domain = fields.get("domain") or f"{name}.{envs[0]['primary'] if envs else conf.get('base_domain', '')}"
    elif fields.get("addr") == "own":
        domain = (fields.get("domain") or "").strip().lower()
        environment = fields.get("environment") or environment
        if not domain:
            addr_err = ("domain", "Give the domain you own.")
        elif environment not in {e["name"] for e in envs}:
            addr_err = ("environment", "Choose an environment you may create sites in.")
    else:
        sub, base = (fields.get("subdomain") or name).strip().lower(), fields.get("domain_base", "")
        owner = next((e for e in envs if base in domains_of(e)), None)
        domain = f"{sub}.{base}"
        environment = owner["name"] if owner else ""
        if not owner:
            addr_err = ("domain_base", "Choose one of the offered domains.")
        elif not LABEL_RE.match(sub):
            addr_err = ("subdomain", "Use lowercase letters, digits and hyphens, without dots, like my-site.")
    repo, ref = fields.get("repo", ""), fields.get("ref") or "main"
    pkg = files.get("package")
    has_pkg = bool(pkg and pkg[0] and pkg[1])
    # The form hides the source not chosen; what stayed in it does not count.
    if fields.get("mode") == "package":
        repo, fields["token"] = "", ""
    elif fields.get("mode") == "git":
        has_pkg = False
    mine = [s for s in h.sites(who) if s.get("owner") == who["user"]]
    taken = {s.get("name") for s in load(os.path.join(DATA, "sites.json"), [])}
    taken |= {r.get("site") for r in h.requests({"admin": True}) if r.get("status") not in ("rejected", "failed")}
    source_field = "package" if fields.get("mode") == "package" else "repo"
    err = None
    if not tpl:
        err = ("template", "Pick a template.")
    elif not SITE_RE.match(name):
        err = ("name", NAME_MSG)
    elif name in taken or name.startswith("canary-"):
        err = ("name", f"A site named {name} exists or is being created.")
    elif addr_err:
        err = addr_err
    elif not DOMAIN_RE.match(domain):
        err = ("domain" if simple or fields.get("addr") == "own" else "subdomain", f"{domain} is not a valid address.")
    elif not who["admin"] and len(mine) >= int(conf.get("site_limit", 10)):
        err = ("name", f"You have reached the limit of {conf.get('site_limit', 10)} sites.")
    elif tpl.get("app") == "wordpress":
        repo, has_pkg = "", False
    elif repo and has_pkg:
        err = ("repo", "Give a repository or a package, not both.")
    elif repo and not (REPO_RE.match(repo) and REF_RE.match(ref) and not ref.startswith("-")):
        err = ("repo", "The repository must be an https:// address ending in .git, and the branch a plain name.")
    elif fields.get("token") and not (repo and TOKEN_RE.fullmatch(fields["token"])):
        err = ("token", "An access token goes with a repository, as one line of printable characters.")
    elif not repo and not has_pkg:
        err = (source_field, "Give a repository or upload a package.")
    elif fields.get("dbInit") and not DBINIT_RE.fullmatch(fields["dbInit"]):
        err = ("dbinit", "The database schema is a .sql (or .js) file inside your site, such as schema.sql or db/schema.sql.")
    elif has_pkg and not PACKAGE_RE.search(pkg[0]):
        err = ("package", "Packages are .zip, .tgz or .tar.gz files.")
    if err:
        return h.new(who, [err], fields)
    if has_pkg:
        h.save_package(name, who["user"], pkg[0], pkg[1])
    source = {"repo": repo, "ref": ref} if repo else ({"upload": True} if has_pkg else {})
    rid = h.write_request({"kind": "create", "user": who["user"], "groups": who["groups"], "site": name,
                              "template": tpl["name"], "runtime": tpl["runtime"], "domain": domain, "environment": environment,
                              "public": bool(fields.get("public")), "source": source,
                              "dbInit": fields.get("dbInit", "") if tpl.get("database") not in (None, "", "none") else ""},
                             token=fields.get("token") or None)
    h.redirect(f"/requests/{rid}")
