#include "Git.h"
#include "GitHttp.h"

#include <algorithm>

using std::string;
using std::vector;

git_remote_callbacks Git::callbacks()
{
	git_remote_callbacks all = GIT_REMOTE_CALLBACKS_INIT;
	all.payload = this;
	// Why the other side didn't take a branch
	all.push_update_reference = [](const char *name, const char *status, void *to)
	{
		if (status)
			static_cast<Git *>(to)->rejected += string(" ! [remote rejected] ") + name + " (" + status + ")\n";
		return 0;
	};
	all.sideband_progress = [](const char *text, int length, void *to)
	{
		static_cast<Git *>(to)->errors.append(text, static_cast<size_t>(length));
		return 0;
	};

	return all;
}

static vector<string> getRemotes(git_repository *repository)
{
	git_strarray list;
	if (git_remote_list(&list, repository) != 0)
		return {};
	vector<string> names(list.strings, list.strings + list.count);
	git_strarray_dispose(&list);

	return names;
}

static Remote find(Git &git, const string &name)
{
	git_remote *raw = nullptr;
	if (git_remote_lookup(&raw, git.repository.get(), name.c_str()) != 0 && git_remote_create_anonymous(&raw, git.repository.get(), name.c_str()) != 0)
		throw Failure{128, "fatal: '" + name + "' does not appear to be a git repository\nfatal: Could not read from remote repository."};
	// Keys are only in other programs
	const string url = git_remote_url(raw) ? git_remote_url(raw) : "";
	const size_t at = url.find('@'), colon = url.find(':');
	const string start = "ssh://";
	if (url.compare(0, start.size(), start) == 0 || (at != string::npos && colon != string::npos && at < colon && url.find("://") == string::npos))
	{
		// git@github.com:name/repository is the same as https://github.com/name/repository
		string address = url.compare(0, start.size(), start) == 0 ? url.substr(start.size()) : url;
		address = address.substr(address.find('@') == string::npos ? 0 : address.find('@') + 1);
		std::replace(address.begin(), address.begin() + static_cast<long>(address.find('/') == string::npos ? address.size() : address.find('/')), ':', '/');
		git.check(git_remote_set_instance_url(raw, ("https://" + address).c_str()));
	}

	return Remote(raw);
}

void Git::remote(const Options &options)
{
	if (options.has("--verbose") || options.has("-v") || options.rest.empty())
	{
		for (const string &name : getRemotes(repository.get()))
		{
			git_remote *raw = nullptr;
			check(git_remote_lookup(&raw, repository.get(), name.c_str()));
			Remote remote(raw);
			const char *url = git_remote_url(raw), *pushed = git_remote_pushurl(raw);
			output += name + "\t" + (url ? url : "") + " (fetch)\n" + name + "\t" + (pushed ? pushed : url ? url : "") + " (push)\n";
		}
		return;
	}
	const string action = options.rest[0], name = options.rest.at(1);
	if (action == "add")
	{
		git_remote *raw = nullptr;
		const int result = git_remote_create(&raw, repository.get(), name.c_str(), options.rest.at(2).c_str());
		git_remote_free(raw);
		if (result == GIT_EEXISTS)
			throw Failure{3, "error: remote " + name + " already exists."};
		check(result);
	}
	else if (action == "remove")
	{
		if (git_remote_delete(repository.get(), name.c_str()) != 0)
			throw Failure{2, "error: No such remote: '" + name + "'"};
	}
	else if (action == "rename")
	{
		git_strarray problems = {};
		const int result = git_remote_rename(&problems, repository.get(), name.c_str(), options.rest.at(2).c_str());
		git_strarray_dispose(&problems);
		check(result);
	}
	else
		throw Failure{1, "git remote " + action + " isn't available on phones"};
}

void Git::download(git_remote *remote, const vector<string> &refs, const Options &options)
{
	git_fetch_options settings = GIT_FETCH_OPTIONS_INIT;
	settings.callbacks = callbacks();
	settings.download_tags = options.has("--tags") ? GIT_REMOTE_DOWNLOAD_TAGS_ALL : GIT_REMOTE_DOWNLOAD_TAGS_UNSPECIFIED;
	if (options.has("--prune") || setting("fetch.prune") == "true")
		settings.prune = GIT_FETCH_PRUNE;
	if (options.has("--depth"))
		settings.depth = atoi(options.get("--depth").c_str());
	if (options.has("--unshallow"))
		settings.depth = GIT_FETCH_DEPTH_UNSHALLOW;
	Strings specs(refs);
	const int result = git_remote_fetch(remote, refs.empty() ? nullptr : &specs.array, &settings, nullptr);
	if (result == GIT_ENOTFOUND && !refs.empty())
		throw Failure{128, "fatal: Couldn't find remote ref " + refs[0]};
	check(result);
}

void Git::fetch(const Options &options)
{
	const vector<string> remotes = getRemotes(repository.get());
	string name = options.rest.empty() ? "" : options.rest[0];
	if (name.empty() && !options.has("--all"))
	{
		if (git_repository_head_detached(repository.get()) != 1)
			name = setting("branch." + shortBranch() + ".remote");
		if (name.empty() && std::find(remotes.begin(), remotes.end(), "origin") != remotes.end())
			name = "origin";
		if (name.empty())
			throw Failure{128, "fatal: No remote repository specified.  Please, specify either a URL or a\nremote name from which new revisions should be fetched."};
	}
	vector<string> refs(options.rest.empty() ? options.rest.end() : options.rest.begin() + 1, options.rest.end());
	if (options.has("--force"))
		for (string &ref : refs)
			ref = ref[0] == '+' ? ref : "+" + ref;
	for (const string &one : options.has("--all") ? remotes : vector<string>{name})
		download(find(*this, one).get(), refs, options);
}

void Git::push(const Options &options)
{
	const string branch = git_repository_head_detached(repository.get()) == 1 ? "" : shortBranch();
	const string own = branch.empty() ? "" : setting("branch." + branch + ".remote"), merge = branch.empty() ? "" : setting("branch." + branch + ".merge");
	const vector<string> remotes = getRemotes(repository.get());
	const string name = !options.rest.empty() ? options.rest[0] : !own.empty() ? own : "origin";
	if (remotes.empty())
		throw Failure{128, "fatal: No configured push destination."};
	const bool isForced = options.has("--force") || options.has("--force-with-lease");
	vector<string> refs(options.rest.empty() ? options.rest.end() : options.rest.begin() + 1, options.rest.end());
	for (string &ref : refs)
	{
		const bool isPlus = ref[0] == '+';
		const string text = isPlus ? ref.substr(1) : ref;
		const size_t colon = text.find(':');
		string from = text.substr(0, colon), to = colon == string::npos ? from : text.substr(colon + 1);
		auto complete = [&](const string &short_)
		{
			git_reference *raw = nullptr;
			if (short_.compare(0, 5, "refs/") == 0 || short_.empty())
				return short_;
			if (short_ == "HEAD")
				return "refs/heads/" + branch;
			const bool isTag = git_reference_lookup(&raw, repository.get(), ("refs/tags/" + short_).c_str()) == 0;
			git_reference_free(raw);
			raw = nullptr;
			const bool isBranch = git_reference_lookup(&raw, repository.get(), ("refs/heads/" + short_).c_str()) == 0;
			git_reference_free(raw);

			return (isTag && !isBranch ? "refs/tags/" : "refs/heads/") + short_;
		};
		to = complete(to);
		ref = options.has("--delete") ? ":" + to : (isPlus || isForced ? "+" : "") + (from.empty() ? "" : complete(from)) + ":" + to;
	}
	if (refs.empty() && !options.has("--tags"))
	{
		if (merge.empty())
			throw Failure{128, "fatal: The current branch " + branch + " has no upstream branch."};
		refs.push_back((isForced ? "+" : "") + ("refs/heads/" + branch + ":" + merge));
	}

	git_strarray list;
	check(git_tag_list(&list, repository.get()));
	const vector<string> tags(list.strings, list.strings + list.count);
	git_strarray_dispose(&list);
	Commit last = head();
	for (const string &tag : tags)
	{
		Object object = parse("refs/tags/" + tag);
		git_object *raw = nullptr;
		const bool isCommit = git_object_peel(&raw, object.get(), GIT_OBJECT_COMMIT) == 0;
		Object target(raw);
		const bool isFollowed = options.has("--follow-tags") && git_object_type(object.get()) == GIT_OBJECT_TAG && isCommit && last && (git_oid_equal(git_object_id(raw), git_commit_id(last.get())) || git_graph_descendant_of(repository.get(), git_commit_id(last.get()), git_object_id(raw)) == 1);
		if (options.has("--tags") || isFollowed)
			refs.push_back("refs/tags/" + tag + ":refs/tags/" + tag);
	}
	if (refs.empty())
		return;

	Remote remote = find(*this, name);
	const string failed = "error: failed to push some refs to '" + string(git_remote_url(remote.get())) + "'";
	// What it was the last time we looked, someone else could have pushed since then
	if (options.has("--force-with-lease"))
	{
		const git_remote_head **heads = nullptr;
		size_t count = 0;
		git_remote_callbacks calls = callbacks();
		check(git_remote_connect(remote.get(), GIT_DIRECTION_FETCH, &calls, nullptr, nullptr));
		check(git_remote_ls(&heads, &count, remote.get()));
		for (const string &ref : refs)
		{
			const string to = ref.substr(ref.find(':') + 1), lease = options.get("--force-with-lease");
			string expected;
			git_oid id;
			if (!lease.empty())
				expected = lease.substr(lease.find(':') + 1);
			else if (to.compare(0, 11, "refs/heads/") == 0 && git_reference_name_to_id(&id, repository.get(), ("refs/remotes/" + name + "/" + to.substr(11)).c_str()) == 0)
				expected = toText(id);
			for (size_t i = 0; i < count; i++)
				if (to == heads[i]->name && toText(heads[i]->oid) != expected)
					throw Failure{1, " ! [rejected]        " + to + " (stale info)\n" + failed};
		}
		check(git_remote_disconnect(remote.get()));
	}

	git_push_options settings = GIT_PUSH_OPTIONS_INIT;
	settings.callbacks = callbacks();
	Strings specs(refs);
	const int result = git_remote_push(remote.get(), &specs.array, &settings);
	if (result == GIT_ENONFASTFORWARD)
		throw Failure{1, " ! [rejected]        " + branch + " -> " + branch + " (non-fast-forward)\n" + failed};
	check(result);
	if (!rejected.empty())
		throw Failure{1, rejected + failed};
	if (options.has("-u"))
		for (const string &ref : refs)
		{
			const size_t start = ref[0] == '+' ? 1 : 0, colon = ref.find(':');
			const string from = ref.substr(start, colon - start), to = ref.substr(colon + 1);
			if (from.compare(0, 11, "refs/heads/") != 0 || to.compare(0, 11, "refs/heads/") != 0)
				continue;
			git_config *raw = nullptr;
			check(git_repository_config(&raw, repository.get()));
			Config config(raw);
			check(git_config_set_string(raw, ("branch." + from.substr(11) + ".remote").c_str(), name.c_str()));
			check(git_config_set_string(raw, ("branch." + from.substr(11) + ".merge").c_str(), to.c_str()));
		}
}

void Git::pull(const Options &options)
{
	if (git_repository_state(repository.get()) == GIT_REPOSITORY_STATE_MERGE)
		throw Failure{128, "error: Pulling is not possible because you have unmerged files."};
	const string branch = shortBranch();
	const bool isGiven = options.rest.size() > 1;
	const string name = isGiven ? options.rest[0] : setting("branch." + branch + ".remote");
	string from = isGiven ? options.rest[1] : setting("branch." + branch + ".merge");
	if (name.empty() || from.empty())
		throw Failure{1, "There is no tracking information for the current branch."};
	from = from.compare(0, 5, "refs/") == 0 ? from : "refs/heads/" + from;

	Remote remote = find(*this, name);
	download(remote.get(), {}, options);
	git_oid id;
	const string tracked = "refs/remotes/" + name + "/" + from.substr(from.find('/', 5) + 1);
	if (git_reference_name_to_id(&id, repository.get(), tracked.c_str()) != 0)
		throw Failure{1, "fatal: Couldn't find remote ref " + from};
	git_annotated_commit *raw = nullptr;
	check(git_annotated_commit_lookup(&raw, repository.get(), &id));
	Annotated other(raw);

	string url = git_remote_url(remote.get());
	if (url.size() > 4 && url.compare(url.size() - 4, 4, ".git") == 0)
		url.resize(url.size() - 4);

	bool isStashed = false;
	if (options.has("--autostash"))
	{
		git_oid stashed;
		const int result = git_stash_save(&stashed, repository.get(), signature("COMMITTER").get(), "autostash", GIT_STASH_DEFAULT);
		isStashed = result == 0;
		check(result == GIT_ENOTFOUND ? 0 : result);
	}
	try
	{
		const string wanted = setting("pull.rebase");
		if (!head())
			check(git_reset(repository.get(), parse(toText(id)).get(), GIT_RESET_HARD, nullptr));
		else if (options.has("-r") || wanted == "true" || wanted == "merges")
		{
			size_t ahead = 0, behind = 0;
			check(git_graph_ahead_behind(&ahead, &behind, repository.get(), git_commit_id(head().get()), &id));
			if (behind > 0)
				rebaseOnto(other.get(), nullptr);
		}
		else
			mergeInto(other.get(), toText(id), "Merge branch '" + from.substr(11) + "' of " + url + (branch == "main" || branch == "master" ? "" : " into " + branch) + "\n");
	}
	catch (const Failure &)
	{
		if (isStashed)
			stash(Options({"pop"}));
		throw;
	}
	if (isStashed && code == 0)
		stash(Options({"pop"}));
}

void Git::clone(const Options &options)
{
	string url = options.rest.at(0);
	const string folder = options.rest.size() > 1 ? options.rest[1] : "";
	git_clone_options settings = GIT_CLONE_OPTIONS_INIT;
	settings.fetch_opts.callbacks = callbacks();
	if (options.has("--depth"))
		settings.fetch_opts.depth = atoi(options.get("--depth").c_str());
	const string branch = options.get("--branch", options.get("-b"));
	if (!branch.empty())
		settings.checkout_branch = branch.c_str();
	git_repository *raw = nullptr;
	const string path = folder[0] == '/' ? folder : command.folder + "/" + folder;
	const int result = git_clone(&raw, url.c_str(), path.c_str(), &settings);
	repository.reset(raw);
	if (result == GIT_EEXISTS)
		throw Failure{128, "fatal: destination path '" + folder + "' already exists and is not an empty directory."};
	check(result);
}

void Git::listRemote(const Options &options)
{
	Remote remote = find(*this, options.rest.at(0));
	git_remote_callbacks calls = callbacks();
	check(git_remote_connect(remote.get(), GIT_DIRECTION_FETCH, &calls, nullptr, nullptr));
	const git_remote_head **heads = nullptr;
	size_t count = 0;
	check(git_remote_ls(&heads, &count, remote.get()));
	for (size_t i = 0; i < count; i++)
	{
		const string name = heads[i]->name;
		const bool isHead = name.compare(0, 11, "refs/heads/") == 0, isTag = name.compare(0, 10, "refs/tags/") == 0;
		if ((options.has("--heads") || options.has("--tags")) && !((isHead && options.has("--heads")) || (isTag && options.has("--tags"))))
			continue;
		output += toText(heads[i]->oid) + "\t" + name + "\n";
	}
}
