"""New site form (each error at its field and in the summary) and the error page."""


def run(api):
    f = api.render
    f("50-new-site-wordpress", "New site: WordPress chosen (content step hidden)", "new", "", {"template": "wordpress", "name": "blog"})
    f("51-new-site-lamp", "New site: PHP + MariaDB chosen (database schema field)", "new", "", {"template": "lamp", "name": "shop", "repo": "https://codeberg.org/ann/shop.git", "ref": "main"})
    f("52-new-site-error-name", "New site: invalid name", "new", [("name", api.modules["new"].NAME_MSG)], {"name": "My Site", "template": "lamp"})
    f("53-new-site-error-repo", "New site: repository refused", "new",
      [("repo", "The repository must be an https:// address ending in .git, and the branch a plain name.")], {"name": "shop", "template": "static", "repo": "git@x:y"})
    f("54-new-site-error-package", "New site: package refused", "new", [("package", "Packages are .zip, .tgz or .tar.gz files.")],
      {"name": "shop", "template": "static", "mode": "package"})
    f("55-new-site-error-template", "New site: no template", "new", [("template", "Pick a template.")], {"name": "shop"})
    f("56-new-site-retry", "New site: retry prefilled from a failed request", "new", "", None, {"from": [api.reqs["create-failed"]]})
    ann = {"user": "ann", "groups": ["webhost"], "admin": False, "csrf": "sample"}
    f("57-not-found-owner", "Not found: lists the viewer's own sites", "fail", 404, "No such site, or not yours.", ann)
    f("58-not-found-no-sites", "Not found: viewer has no sites", "fail", 404, "No such page.", dict(ann, user="bob"))
    f("59-error-plain", "Other error: short plain message", "fail", 409, "A site named shop exists or is being created.", ann)
