# Project: <client / project name>

Magento <2.4.x> <Open Source | Adobe Commerce>, PHP <8.x>, local env on <DDEV | Warden>.
Custom code lives in `app/code/<Vendor>/` (and `<packages path, if any>`).
Frontend: <Hyvä | Luma | headless via GraphQL>.

General rules, commands (`m2 ...`) and workflow come from the magento-harness plugin;
this file holds only what is specific to this project.

## Project gotchas

Append here whenever something project-specific cost time to discover.

- <e.g. ERP sync cron rewrites stock every 15 min - disable it when testing MSI>
