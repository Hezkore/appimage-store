module sources.gitlab;

import std.json : JSONValue;

import sources.releases : Asset, ReleaseSource;

ReleaseSource gitlabSource()
{
	return new ReleaseSource("GitLab", "https://gitlab.com", "%s/api/v4/projects/%s/releases?per_page=10", &readLinkAssets,
		true);
}

/// GitLab keeps release files as links, with the file name as the link's name
private Asset[] readLinkAssets(JSONValue release)
{
	Asset[] assets;
	
	foreach (link; release["assets"]["links"].array)
	{
		auto direct = "direct_asset_url" in link;
		
		assets ~= Asset(link["name"].str, direct ? direct.str : link["url"].str);
	}
	
	return assets;
}
