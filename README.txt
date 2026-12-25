BUILD YOURSELF — merged website package

1. Back up your current GitHub repository before replacing anything.
2. Upload the contents of this package to the ROOT of your existing GitHub Pages repository.
3. Replace the existing index.html with this merged index.html.
4. Add manifest.webmanifest, service-worker.js, and the icons folder.
5. Keep your existing setup.sql, README.md, PowerShell script, and cosmic background file.

The merged index keeps the supplied page content and adds:
- shared platform settings lookup (get_buildyourself_platform_config)
- website maintenance overlay
- feature flag support for elements marked data-feature-flag
- PWA manifest and service-worker registration

Feature flags only hide/show elements that already have a matching data-feature-flag attribute.
The minimum supported app version is not enforced by this website build.
A successful static syntax check does not prove the Supabase RPC is available or permitted.
