module sources.codeberg;

import sources.releases : ReleaseSource, readBrowserDownloadAssets;

ReleaseSource codebergSource()
{
	return new ReleaseSource("Codeberg", "https://codeberg.org", "%s/api/v1/repos/%s/releases?limit=10",
		&readBrowserDownloadAssets);
}
