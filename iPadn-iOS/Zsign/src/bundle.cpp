#include "bundle.h"
#include "base64.h"
#include "common.h"
#include "macho.h"
#include "sys/stat.h"
#include "sys/types.h"

std::set<std::string> ZBundle::s_skipSignPaths;

static bool IsMachOFile(const string& path)
{
	FILE* file = fopen(path.c_str(), "rb");
	if (NULL == file) return false;
	unsigned char magic[4] = {0, 0, 0, 0};
	const size_t readSize = fread(magic, 1, sizeof(magic), file);
	fclose(file);
	if (readSize != sizeof(magic)) return false;
	return
		(magic[0] == 0xFE && magic[1] == 0xED && magic[2] == 0xFA && (magic[3] == 0xCE || magic[3] == 0xCF)) ||
		((magic[0] == 0xCE || magic[0] == 0xCF) && magic[1] == 0xFA && magic[2] == 0xED && magic[3] == 0xFE) ||
		(magic[0] == 0xCA && magic[1] == 0xFE && magic[2] == 0xBA && (magic[3] == 0xBE || magic[3] == 0xBF)) ||
		((magic[0] == 0xBE || magic[0] == 0xBF) && magic[1] == 0xBA && magic[2] == 0xFE && magic[3] == 0xCA);
}

bool ZBundle::IsSignPathSkipped(const std::string& path)
{
	if (path.empty()) return false;
	for (const std::string& skipPath : s_skipSignPaths) {
		if (path == skipPath) return true;
		if (path.size() > skipPath.size() &&
			path.compare(0, skipPath.size(), skipPath) == 0 &&
			path[skipPath.size()] == '/') {
			return true;
		}
	}
	return false;
}

static bool HasStringPrefix(const string& value, const string& prefix)
{
	return value.size() >= prefix.size() &&
		value.compare(0, prefix.size(), prefix) == 0;
}

static bool ExpandProfileWildcard(const string& value,
								  const string& appIdentifierPrefix,
								  const string& bundleId,
								  string& expanded)
{
	const string prefix = appIdentifierPrefix + ".";
	if (!HasStringPrefix(value, prefix)) return false;
	const string pattern = value.substr(prefix.size());
	if (pattern == "*") {
		expanded = prefix + bundleId;
		return true;
	}
	if (!pattern.empty() && pattern[pattern.size() - 1] == '*') {
		const string fixed = pattern.substr(0, pattern.size() - 1);
		if (HasStringPrefix(bundleId, fixed)) {
			expanded = prefix + bundleId;
			return true;
		}
	}
	return false;
}

// Provisioning profiles may contain wildcard application identifiers. The
// Build-test marker: [build-test-2.6.12]
// signed executable must carry the concrete identifier for the bundle being
// signed; copying the profile's wildcard value verbatim can install but fail
// at launch when iOS validates the code-signing entitlements.
static bool NormalizeBundleEntitlements(ZSignAsset* signAsset, const string& bundleId)
{
	if (NULL == signAsset || signAsset->m_strEntitleData.empty()) return true;

	jvalue entitlements;
	if (!entitlements.read_plist(signAsset->m_strEntitleData)) {
		ZLog::Error(">>> Can't parse signing entitlements!\n");
		return false;
	}

	const string applicationIdentifier = entitlements["application-identifier"].as_cstr();
	const size_t separator = applicationIdentifier.find('.');
	if (separator == string::npos || separator == 0 || separator + 1 >= applicationIdentifier.size()) {
		ZLog::Error(">>> Provisioning entitlements have no valid application-identifier!\n");
		return false;
	}
	const string appIdentifierPrefix = applicationIdentifier.substr(0, separator);
	const string appIdentifierPattern = applicationIdentifier.substr(separator + 1);
	const bool matches = appIdentifierPattern == "*" ||
		(!appIdentifierPattern.empty() && appIdentifierPattern[appIdentifierPattern.size() - 1] == '*'
			? HasStringPrefix(bundleId, appIdentifierPattern.substr(0, appIdentifierPattern.size() - 1))
			: appIdentifierPattern == bundleId);
	if (!matches) {
		ZLog::ErrorV(">>> Provisioning application-identifier does not cover bundle: %s / %s\n",
					 applicationIdentifier.c_str(), bundleId.c_str());
		return false;
	}

	entitlements["application-identifier"] = appIdentifierPrefix + "." + bundleId;

	// Expand wildcard keychain groups only when they cover this bundle. Explicit
	// shared groups remain untouched.
	jvalue& keychainGroups = entitlements["keychain-access-groups"];
	if (keychainGroups.is_array()) {
		for (size_t i = 0; i < keychainGroups.size(); ++i) {
			const string group = keychainGroups[i].as_cstr();
			string expanded;
			if (ExpandProfileWildcard(group, appIdentifierPrefix, bundleId, expanded)) {
				keychainGroups[i] = expanded;
			}
		}
	}

	// This profile entitlement is also commonly emitted as TEAMID.*.
	if (entitlements.has("com.apple.developer.ubiquity-kvstore-identifier")) {
		const string ubiquity = entitlements["com.apple.developer.ubiquity-kvstore-identifier"].as_cstr();
		string expanded;
		if (ExpandProfileWildcard(ubiquity, appIdentifierPrefix, bundleId, expanded)) {
			entitlements["com.apple.developer.ubiquity-kvstore-identifier"] = expanded;
		}
	}

	entitlements.style_write_plist(signAsset->m_strEntitleData);
	return true;
}

ZBundle::ZBundle()
{
	m_pSignAsset = NULL;
	m_bForceSign = false;
	m_bWeakInject = false;
	signFailedFiles = "";
}

bool ZBundle::FindAppFolder(const string& strFolder, string& strAppFolder)
{
	if (ZFile::IsPathSuffix(strFolder, ".app") || ZFile::IsPathSuffix(strFolder, ".appex")) {
		strAppFolder = strFolder;
		return true;
	}

	ZFile::EnumFolder(strFolder.c_str(), true, [&](bool bFolder, const string& strPath) {
		string strName = ZUtil::GetBaseName(strPath.c_str());
		if ("__MACOSX" == strName) {
			return true;
		}
		return false;
	}, [&](bool bFolder, const string& strPath) {
		if (bFolder) {
			if (ZFile::IsPathSuffix(strPath, ".app") || ZFile::IsPathSuffix(strPath, ".appex")) {
				strAppFolder = strPath;
				return true;
			}
		}
		return false;
	});

	return (!strAppFolder.empty());
}

bool ZBundle::GetSignFolderInfo(const string& strFolder, jvalue& jvNode, bool bGetName)
{
	string strInfoPlistData;
	string strInfoPlistPath = strFolder + "/Info.plist";
	ZFile::ReadFile(strInfoPlistPath.c_str(), strInfoPlistData);

	jvalue jvInfo;
	jvInfo.read_plist(strInfoPlistData);
	string strBundleId = jvInfo["CFBundleIdentifier"];
	string strBundleExe = jvInfo["CFBundleExecutable"];
	string strBundleVersion = jvInfo["CFBundleVersion"];
	if (strBundleId.empty() || strBundleExe.empty()) {
		return false;
	}

	string strInfoSHA1;
	string strInfoSHA256;
	ZSHA::SHABase64(strInfoPlistData, strInfoSHA1, strInfoSHA256);

	jvNode["bundle_id"] = strBundleId;
	jvNode["bundle_version"] = strBundleVersion;
	jvNode["bundle_executable"] = strBundleExe;
	jvNode["sha1"] = strInfoSHA1;
	jvNode["sha256"] = strInfoSHA256;
	if (!jvNode.has("path")) {
		jvNode["path"] = strFolder.substr(m_strAppFolder.size() + 1);
	}

	if (bGetName) {
		string strBundleName = jvInfo["CFBundleDisplayName"];
		if (strBundleName.empty()) {
			strBundleName = jvInfo["CFBundleName"].as_cstr();
		}
		jvNode["name"] = strBundleName;
	}

	return true;
}

bool ZBundle::GetObjectsToSign(const string& strFolder, jvalue& jvInfo)
{
	vector<string> allBundles;
	
	std::function<void(const string&)> findAllBundles = [&](const string& currentPath) {
		ZFile::EnumFolder(currentPath.c_str(), false, NULL, [&](bool bFolder, const string& strPath) {
			if (bFolder) {
				if (ZFile::IsPathSuffix(strPath, ".app") ||
					ZFile::IsPathSuffix(strPath, ".appex") ||
					ZFile::IsPathSuffix(strPath, ".framework") ||
					ZFile::IsPathSuffix(strPath, ".xctest")) {
					allBundles.push_back(strPath);
					findAllBundles(strPath);
				} else {
					findAllBundles(strPath);
				}
			}
			return false;
		});
	};
	
	findAllBundles(strFolder);
	
	sort(allBundles.begin(), allBundles.end(), [](const string& a, const string& b) {
		size_t depthA = count(a.begin(), a.end(), '/');
		size_t depthB = count(b.begin(), b.end(), '/');
		// deeper paths first
		return depthA > depthB;
	});
	
	for (const string& bundlePath : allBundles) {
		jvalue jvNode;
		if (GetSignFolderInfo(bundlePath, jvNode)) {
			jvInfo["folders"].push_back(jvNode);
		} else if (!ZFile::IsPathSuffix(bundlePath, ".app")) {
			// A malformed appex/framework/test bundle must not be silently omitted.
			ZLog::ErrorV(">>> Can't read required nested bundle metadata! %s\n", bundlePath.c_str());
			return false;
		}
	}
	
	// Collect every loose Mach-O owned by this bundle, regardless of filename
	// extension. Nested code bundles are signed independently, and this bundle's
	// CFBundleExecutable is signed with its CodeResources below.
	jvalue bundleInfo;
	bundleInfo.read_plist_from_file("%s/Info.plist", strFolder.c_str());
	const string ownExecutable = bundleInfo["CFBundleExecutable"].as_cstr();
	const string ownExecutablePath = ownExecutable.empty() ? "" : strFolder + "/" + ownExecutable;
	std::function<void(const string&)> collectBundleMachO = [&](const string& currentPath) {
		ZFile::EnumFolder(currentPath.c_str(), false, NULL, [&](bool bFolder, const string& strPath) {
			if (bFolder) {
				if (ZFile::IsPathSuffix(strPath, ".app") ||
					ZFile::IsPathSuffix(strPath, ".appex") ||
					ZFile::IsPathSuffix(strPath, ".framework") ||
					ZFile::IsPathSuffix(strPath, ".xctest") ||
					ZFile::IsPathSuffix(strPath, ".dSYM")) {
					return false;
				}
				collectBundleMachO(strPath);
			} else if (strPath != ownExecutablePath && IsMachOFile(strPath)) {
				jvInfo["files"].push_back(strPath.substr(m_strAppFolder.size() + 1));
			}
			return false;
		});
	};
	collectBundleMachO(strFolder);
	
	return true;
}

bool ZBundle::GenerateCodeResources(const string& strFolder, jvalue& jvCodeRes)
{
	set<string> setFiles;
	ZFile::EnumFolder(strFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		if (!bFolder) {
			string strNode = strPath.substr(strFolder.size() + 1);
			ZUtil::StringReplace(strNode, "\\", "/");
			setFiles.insert(strNode);
		}
		return false;
	});

	jvalue jvInfo;
	jvInfo.read_plist_from_file("%s/Info.plist", strFolder.c_str());
	string strBundleExe = jvInfo["CFBundleExecutable"];

#ifdef _WIN32
	iconv ic;
	strBundleExe = ic.U82A(strBundleExe);
#endif

	setFiles.erase("_CodeSignature/CodeResources");
	setFiles.erase(strBundleExe);
	
	jvCodeRes.clear();
	jvCodeRes["files"] = jvalue(jvalue::E_OBJECT);
	jvCodeRes["files2"] = jvalue(jvalue::E_OBJECT);

	for (string strKey : setFiles) {
		string strFile = strFolder + "/" + strKey;
		string strSHA1Base64;
		string strSHA256Base64;
		ZSHA::SHABase64File(strFile.c_str(), strSHA1Base64, strSHA256Base64);

#ifdef _WIN32
		strKey = ic.A2U8(strKey);
#endif

		bool bomit1 = false;
		bool bomit2 = false;

		if (ZFile::IsPathSuffix(strKey, ".lproj/locversion.plist")) {
			bomit1 = true;
			bomit2 = true;
		}

		if (ZFile::IsPathSuffix(strKey, ".DS_Store") || "Info.plist" == strKey || "PkgInfo" == strKey) {
			bomit2 = true;
		}

		if (!bomit1) {
			if (string::npos != strKey.rfind(".lproj/")) {
				jvCodeRes["files"][strKey]["hash"] = "data:" + strSHA1Base64;
				jvCodeRes["files"][strKey]["optional"] = true;
			} else {
				jvCodeRes["files"][strKey] = "data:" + strSHA1Base64;
			}
		}

		if (!bomit2) {
			jvCodeRes["files2"][strKey]["hash"] = "data:" + strSHA1Base64;
			jvCodeRes["files2"][strKey]["hash2"] = "data:" + strSHA256Base64;
			if (string::npos != strKey.rfind(".lproj/")) {
				jvCodeRes["files2"][strKey]["optional"] = true;
			}
		}
	}

	jvCodeRes["rules"]["^.*"] = true;
	jvCodeRes["rules"]["^.*\\.lproj/"]["optional"] = true;
	jvCodeRes["rules"]["^.*\\.lproj/"]["weight"] = 1000.0;
	jvCodeRes["rules"]["^.*\\.lproj/locversion.plist$"]["omit"] = true;
	jvCodeRes["rules"]["^.*\\.lproj/locversion.plist$"]["weight"] = 1100.0;
	jvCodeRes["rules"]["^Base\\.lproj/"]["weight"] = 1010.0;
	jvCodeRes["rules"]["^version.plist$"] = true;

	jvCodeRes["rules2"]["^.*"] = true;
	jvCodeRes["rules2"][".*\\.dSYM($|/)"]["weight"] = 11.0;
	jvCodeRes["rules2"]["^(.*/)?\\.DS_Store$"]["omit"] = true;
	jvCodeRes["rules2"]["^(.*/)?\\.DS_Store$"]["weight"] = 2000.0;
	jvCodeRes["rules2"]["^.*\\.lproj/"]["optional"] = true;
	jvCodeRes["rules2"]["^.*\\.lproj/"]["weight"] = 1000.0;
	jvCodeRes["rules2"]["^.*\\.lproj/locversion.plist$"]["omit"] = true;
	jvCodeRes["rules2"]["^.*\\.lproj/locversion.plist$"]["weight"] = 1100.0;
	jvCodeRes["rules2"]["^Base\\.lproj/"]["weight"] = 1010.0;
	jvCodeRes["rules2"]["^Info\\.plist$"]["omit"] = true;
	jvCodeRes["rules2"]["^Info\\.plist$"]["weight"] = 20.0;
	jvCodeRes["rules2"]["^PkgInfo$"]["omit"] = true;
	jvCodeRes["rules2"]["^PkgInfo$"]["weight"] = 20.0;
	jvCodeRes["rules2"]["^embedded\\.provisionprofile$"]["weight"] = 20.0;
	jvCodeRes["rules2"]["^version\\.plist$"]["weight"] = 20.0;

	return true;
}

void ZBundle::GetChangedFiles(jvalue& jvNode, vector<string>& arrChangedFiles)
{
	if (jvNode.has("files")) {
		for (size_t i = 0; i < jvNode["files"].size(); i++) {
			arrChangedFiles.push_back(jvNode["files"][i]);
		}
	}

	if (jvNode.has("folders")) {
		for (size_t i = 0; i < jvNode["folders"].size(); i++) {
			jvalue& jvSubNode = jvNode["folders"][i];
			GetChangedFiles(jvSubNode, arrChangedFiles);
			string strPath = jvSubNode["path"];
			arrChangedFiles.push_back(strPath + "/_CodeSignature/CodeResources");
			arrChangedFiles.push_back(strPath + "/" + jvSubNode["bundle_executable"].as_string());
		}
	}
}

void ZBundle::GetNodeChangedFiles(jvalue& jvNode, bool excludeProvisioning)
{
	if (jvNode.has("folders")) {
		for (size_t i = 0; i < jvNode["folders"].size(); i++) {
			GetNodeChangedFiles(jvNode["folders"][i], excludeProvisioning);
		}
	}

	vector<string> arrChangedFiles;
	GetChangedFiles(jvNode, arrChangedFiles);
	for (size_t i = 0; i < arrChangedFiles.size(); i++) {
		jvNode["changed"].push_back(arrChangedFiles[i]);
	}
	
	if (excludeProvisioning) {
		if ("/" == jvNode["path"]) { // root
			jvNode["changed"].push_back("embedded.mobileprovision");
		}
	}
}

bool ZBundle::SignNode(jvalue& jvNode)
{
	string strNodePath = jvNode["path"];
	if (!strNodePath.empty() && ZBundle::IsSignPathSkipped(strNodePath)) {
		ZLog::PrintV(">>> Skip independently signed bundle: \t%s\n", strNodePath.c_str());
		return true;
	}

	bool bAllNestedBundlesSucceeded = true;
	if (jvNode.has("folders")) {
		for (size_t i = 0; i < jvNode["folders"].size(); i++) {
			if (!SignNode(jvNode["folders"][i])) {
				bAllNestedBundlesSucceeded = false;
				string strChildPath = jvNode["folders"][i]["path"];
				signFailedFiles += strChildPath;
				signFailedFiles += "\n";
				// Continue with sibling bundles to collect all recoverable failures.
			}
		}
	}

	// Sign this bundle's own loose dylibs after nested bundles are final, but
	// before generating this bundle's CodeResources seal.
	bool bAllDylibsSucceeded = true;
	if (jvNode.has("files")) {
		for (size_t i = 0; i < jvNode["files"].size(); i++) {
			string strFile = jvNode["files"][i];
			if (ZBundle::IsSignPathSkipped(strFile)) {
				ZLog::PrintV(">>> Skip independently signed file: \t%s\n", strFile.c_str());
				continue;
			}
			ZLog::PrintV(">>> SignFile: \t%s\n", strFile.c_str());
			ZMachO macho;
			const bool initialized = macho.InitV("%s/%s", m_strAppFolder.c_str(), strFile.c_str());
			// Some packages use the .so suffix for non-Mach-O resources. Zsign
			// cannot sign those files; they are not code and must not block the IPA.
			if (!initialized && ZFile::IsPathSuffix(strFile, ".so")) {
				ZLog::PrintV(">>> Skip non-Mach-O .so resource: %s\\n", strFile.c_str());
				continue;
			}
			if (!initialized || !macho.Sign(m_pSignAsset, m_bForceSign, "", "", "", "")) {
				bAllDylibsSucceeded = false;
				signFailedFiles += strFile;
				signFailedFiles += "\n";
				ZLog::ErrorV(">>> Sign dylib failed: %s\n", strFile.c_str());
				// Continue signing remaining dylibs; the bundle will not be sealed
				// or reported successful while any required dylib remains unsigned.
			}
		}
	}
	if (!bAllNestedBundlesSucceeded || !bAllDylibsSucceeded) {
		return false;
	}

	jbase64 b64;
	string strInfoSHA1;
	string strInfoSHA256;
	string strFolder = jvNode["path"];
	string strBundleId = jvNode["bundle_id"];
	string strBundleExe = jvNode["bundle_executable"];
	b64.decode(jvNode["sha1"].as_cstr(), strInfoSHA1);
	b64.decode(jvNode["sha256"].as_cstr(), strInfoSHA256);
	if (strBundleId.empty() || strBundleExe.empty() || strInfoSHA1.empty() ||
		strInfoSHA256.empty()) {
		ZLog::ErrorV(">>> Can't get BundleID or BundleExecute or Info.plist SHASum in Info.plist! %s\n", strFolder.c_str());
		return false;
	}

#ifdef _WIN32
	iconv ic;
	strBundleExe = ic.U82A(strBundleExe);
#endif

	string strBaseFolder = m_strAppFolder;
	if ("/" != strFolder) {
		strBaseFolder += "/";
		strBaseFolder += strFolder;
	}

	string strExePath = strBaseFolder + "/" + strBundleExe;
	ZLog::PrintV(">>> SignFolder: %s, (%s)\n", ("/" == strFolder) ? ZUtil::GetBaseName(m_strAppFolder.c_str()) : strFolder.c_str(), strBundleExe.c_str());

	ZMachO macho;
	if (!macho.Init(strExePath.c_str())) {
		ZLog::ErrorV(">>> Can't parse BundleExecute file! %s\n", strExePath.c_str());
		signFailedFiles += strExePath;
		signFailedFiles += "\n";
		return false;
	}

	ZFile::CreateFolderV("%s/_CodeSignature", strBaseFolder.c_str());
	string strCodeResFile = strBaseFolder + "/_CodeSignature/CodeResources";

	jvalue jvCodeRes;
	if (!m_bForceSign) {
		jvCodeRes.read_plist_from_file(strCodeResFile.c_str());
	}

	if (m_bForceSign || jvCodeRes.is_null()) { // create
		if (!GenerateCodeResources(strBaseFolder, jvCodeRes)) {
			ZLog::ErrorV(">>> Create CodeResources failed! %s\n", strBaseFolder.c_str());
			return false;
		}
	} else if (jvNode.has("changed")) { // use existsed
		for (size_t i = 0; i < jvNode["changed"].size(); i++) {
			string strFile = jvNode["changed"][i].as_cstr();
			string strRealFile = m_strAppFolder + "/" + strFile;

			string strFileSHA1;
			string strFileSHA256;
			if (!ZSHA::SHABase64File(strRealFile.c_str(), strFileSHA1, strFileSHA256)) {
				ZLog::ErrorV(">>> Can't get changed file SHASum! %s", strFile.c_str());
				return false;
			}

			string strKey = strFile;
			if ("/" != strFolder) {
				strKey = strFile.substr(strFolder.size() + 1);
			}

			jvCodeRes["files"][strKey] = "data:" + strFileSHA1;
			jvCodeRes["files2"][strKey]["hash"] = "data:" + strFileSHA1;
			jvCodeRes["files2"][strKey]["hash2"] = "data:" + strFileSHA256;

			ZLog::DebugV("\t\tChanged file: %s, %s\n", strFileSHA1.c_str(), strKey.c_str());
		}
	}

	string strCodeResData;
	jvCodeRes.style_write_plist(strCodeResData);
	if (!ZFile::WriteFile(strCodeResFile.c_str(), strCodeResData)) {
		ZLog::ErrorV("\tWriting CodeResources failed! %s\n", strCodeResFile.c_str());
		return false;
	}

	bool bForceSign = m_bForceSign;
	if ("/" == strFolder) { // inject dylib
		bool bAllInjectionsSucceeded = true;
		for (const string& strDylibFile : m_arrInjectDylibs) {
			if (macho.InjectDylib(m_bWeakInject, strDylibFile.c_str())) {
				bForceSign = true;
			} else {
				bAllInjectionsSucceeded = false;
				signFailedFiles += strDylibFile;
				signFailedFiles += "\n";
				ZLog::ErrorV(">>> Inject dylib failed: %s\n", strDylibFile.c_str());
			}
		}
		if (!bAllInjectionsSucceeded) {
			// Do not sign or package an executable after a requested plugin failed to load.
			return false;
		}
	}

	if (!macho.Sign(m_pSignAsset, bForceSign, strBundleId, strInfoSHA1, strInfoSHA256, strCodeResData)) {
		return false;
	}

	return true;
}

bool ZBundle::ModifyPluginsBundleId(const string& strOldBundleId, const string& strNewBundleId)
{
	vector<string> arrFolders;
	ZFile::EnumFolder(m_strAppFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
		if (bFolder) {
			if (ZFile::IsPathSuffix(strPath, ".app") || ZFile::IsPathSuffix(strPath, ".appex")) {
				arrFolders.push_back(strPath);
			}
		}
		return false;
	});

	for (const string& strFolder: arrFolders) {
		string strRelative = strFolder.size() > m_strAppFolder.size() + 1
			? strFolder.substr(m_strAppFolder.size() + 1)
			: "";
		if (ZBundle::IsSignPathSkipped(strRelative)) {
			ZLog::PrintV(">>> Skip plugin bundle id change: \t%s\n", strRelative.c_str());
			continue;
		}
		jvalue jvInfo;
		if (!jvInfo.read_plist_from_file("%s/Info.plist", strFolder.c_str())) {
			ZLog::WarnV(">>> Can't find Plugin's Info.plist! %s\n", strFolder.c_str());
			continue;
		}

		string strOldPIBundleID = jvInfo["CFBundleIdentifier"];
		string strNewPIBundleID = strOldPIBundleID;
		ZUtil::StringReplace(strNewPIBundleID, strOldBundleId, strNewBundleId);
		jvInfo["CFBundleIdentifier"] = strNewPIBundleID;
		ZLog::PrintV(">>> BundleId: \t%s -> %s, Plugin\n", strOldPIBundleID.c_str(), strNewPIBundleID.c_str());

		if (jvInfo.has("WKCompanionAppBundleIdentifier")) {
			string strOldWKCBundleID = jvInfo["WKCompanionAppBundleIdentifier"];
			string strNewWKCBundleID = strOldWKCBundleID;
			ZUtil::StringReplace(strNewWKCBundleID, strOldBundleId, strNewBundleId);
			jvInfo["WKCompanionAppBundleIdentifier"] = strNewWKCBundleID;
			ZLog::PrintV(">>> BundleId: \t%s -> %s, Plugin-WKCompanionAppBundleIdentifier\n", strOldWKCBundleID.c_str(), strNewWKCBundleID.c_str());
		}

		if (jvInfo.has("NSExtension")) {
			if (jvInfo["NSExtension"].has("NSExtensionAttributes")) {
				if (jvInfo["NSExtension"]["NSExtensionAttributes"].has("WKAppBundleIdentifier")) {
					string strOldWKBundleID = jvInfo["NSExtension"]["NSExtensionAttributes"]["WKAppBundleIdentifier"];
					string strNewWKBundleID = strOldWKBundleID;
					ZUtil::StringReplace(strNewWKBundleID, strOldBundleId, strNewBundleId);
					jvInfo["NSExtension"]["NSExtensionAttributes"]["WKAppBundleIdentifier"] = strNewWKBundleID;
					ZLog::PrintV(">>> BundleId: \t%s -> %s, NSExtension-NSExtensionAttributes-WKAppBundleIdentifier\n", strOldWKBundleID.c_str(), strNewWKBundleID.c_str());
				}
			}
		}

		jvInfo.style_write_plist_to_file("%s/Info.plist", strFolder.c_str());
	}

	return true;
}

bool ZBundle::ModifyBundleInfo(const string& strBundleId, const string& strBundleVersion, const string& strDisplayName)
{
	jvalue jvInfo;
	if (!jvInfo.read_plist_from_file("%s/Info.plist", m_strAppFolder.c_str())) {
		ZLog::ErrorV(">>> Can't find app's Info.plist! %s\n", m_strAppFolder.c_str());
		return false;
	}

	if (!strBundleId.empty()) {
		string strOldBundleId = jvInfo["CFBundleIdentifier"];
		jvInfo["CFBundleIdentifier"] = strBundleId;
		ZLog::PrintV(">>> BundleId: \t%s -> %s\n", strOldBundleId.c_str(), strBundleId.c_str());
		ModifyPluginsBundleId(strOldBundleId, strBundleId);
	}

	if (!strDisplayName.empty()) {

		string strNewDisplayName = strDisplayName;

#ifdef _WIN32
		iconv ic;
		strNewDisplayName = ic.A2U8(strDisplayName);
#endif

		string strOldDisplayName = jvInfo["CFBundleDisplayName"];
		if (strOldDisplayName.empty()) {
			strOldDisplayName = jvInfo["CFBundleName"].as_cstr();
		}

		jvInfo["CFBundleName"] = strNewDisplayName;
		jvInfo["CFBundleDisplayName"] = strNewDisplayName;

		// Update every root-app localized display name. A localized InfoPlist.strings
		// value takes precedence over Info.plist on the device, so changing only the
		// Chinese localization leaves the old name visible on other system languages.
		bool bLocalizationUpdateSucceeded = true;
		ZFile::EnumFolder(m_strAppFolder.c_str(), true, NULL, [&](bool bFolder, const string& strPath) {
			if (bFolder || !ZFile::IsPathSuffix(strPath, ".lproj/InfoPlist.strings")) {
				return false;
			}

			string strRelativePath = strPath.substr(m_strAppFolder.size() + 1);
			// Only update localization files directly inside the main .app.
			// Do not rename nested extensions, frameworks, or watch apps.
			size_t firstSlash = strRelativePath.find('/');
			if (firstSlash == string::npos ||
				strRelativePath.find('/', firstSlash + 1) != string::npos) {
				return false;
			}

			jvalue jvInfoStrings;
			if (!jvInfoStrings.read_plist_from_file("%s", strPath.c_str())) {
				bLocalizationUpdateSucceeded = false;
				ZLog::ErrorV(">>> Can't read localized InfoPlist.strings! %s\n", strPath.c_str());
				return false;
			}

			jvInfoStrings["CFBundleName"] = strNewDisplayName;
			jvInfoStrings["CFBundleDisplayName"] = strNewDisplayName;
			if (!jvInfoStrings.style_write_plist_to_file("%s", strPath.c_str())) {
				bLocalizationUpdateSucceeded = false;
				ZLog::ErrorV(">>> Can't write localized InfoPlist.strings! %s\n", strPath.c_str());
			}
			return false;
		});
		if (!bLocalizationUpdateSucceeded) {
			return false;
		}

#ifdef _WIN32
		strOldDisplayName = ic.U82A(strOldDisplayName);
		strNewDisplayName = ic.U82A(strNewDisplayName);
#endif

		ZLog::PrintV(">>> BundleName: %s -> %s\n", strOldDisplayName.c_str(), strNewDisplayName.c_str());
	}

	if (!strBundleVersion.empty()) {
		string strOldBundleVersion = jvInfo["CFBundleVersion"];
		jvInfo["CFBundleVersion"] = strBundleVersion;
		jvInfo["CFBundleShortVersionString"] = strBundleVersion;
		ZLog::PrintV(">>> BundleVersion: %s -> %s\n", strOldBundleVersion.c_str(), strBundleVersion.c_str());
	}

	jvInfo.style_write_plist_to_file("%s/Info.plist", m_strAppFolder.c_str());
	return true;
}

bool ZBundle::SignFolder(ZSignAsset* pSignAsset,
							const string& strFolder,
							const string& strBundleId,
							const string& strBundleVersion,
							const string& strDisplayName,
							const vector<string>& arrInjectDylibs,
							bool bForce,
							bool bWeakInject,
							bool bEnableCache,
							bool excludeProvisioning)
{
	m_bForceSign = bForce;
	m_pSignAsset = pSignAsset;
	m_bWeakInject = bWeakInject;
	if (NULL == m_pSignAsset) {
		return false;
	}

	if (!FindAppFolder(strFolder, m_strAppFolder)) {
		ZLog::ErrorV(">>> Can't find app folder! %s\n", strFolder.c_str());
		return false;
	}

	if (!strBundleId.empty() || !strDisplayName.empty() || !strBundleVersion.empty()) {
		m_bForceSign = true;
		if (!ModifyBundleInfo(strBundleId, strBundleVersion, strDisplayName)) {
			return false;
		}
	}

	// Resolve wildcard profile entitlements against this exact app/extension ID
	// before generating its CodeDirectory. Each nested target is signed in its
	// own Zsign invocation and therefore receives its own concrete identifier.
	jvalue appInfo;
	if (!appInfo.read_plist_from_file("%s/Info.plist", m_strAppFolder.c_str())) {
		ZLog::ErrorV(">>> Can't read bundle Info.plist for entitlement normalization: %s\n", m_strAppFolder.c_str());
		return false;
	}
	const string effectiveBundleId = appInfo["CFBundleIdentifier"].as_cstr();
	if (effectiveBundleId.empty() || !NormalizeBundleEntitlements(pSignAsset, effectiveBundleId)) {
		ZLog::ErrorV(">>> Can't normalize signing entitlements for bundle: %s\n", m_strAppFolder.c_str());
		return false;
	}

	ZFile::RemoveFileV("%s/embedded.mobileprovision", m_strAppFolder.c_str());
	if (!pSignAsset->m_strProvData.empty()) {
		if (excludeProvisioning) {
			if (!ZFile::WriteFileV(pSignAsset->m_strProvData, "%s/embedded.mobileprovision", m_strAppFolder.c_str())) { // embedded.mobileprovision
				ZLog::ErrorV(">>> Can't write embedded.mobileprovision!\n");
				return false;
			}
		}
	}

	if (!arrInjectDylibs.empty()) {
		m_bForceSign = true;
		bool bAllPluginsCopied = true;
		for (const string& strDylibFile : arrInjectDylibs) {
			string strFileName = ZUtil::GetBaseName(strDylibFile.c_str());
			if (ZFile::CopyFileV(strDylibFile.c_str(), "%s/%s", m_strAppFolder.c_str(), strFileName.c_str())) {
				m_arrInjectDylibs.push_back("@executable_path/" + strFileName);
			} else {
				bAllPluginsCopied = false;
				signFailedFiles += strDylibFile;
				signFailedFiles += "\n";
				ZLog::ErrorV(">>> Copy injection dylib failed: %s\n", strDylibFile.c_str());
			}
		}
		if (!bAllPluginsCopied) {
			return false;
		}
	}

	string strCacheName;
	ZSHA::SHA1Text(m_strAppFolder, strCacheName);
	if (!ZFile::IsFileExistsV("./.zsign_cache/%s.json", strCacheName.c_str())) {
		m_bForceSign = true;
	}

	jvalue jvRoot;
	if (m_bForceSign) {
		jvRoot["path"] = "/";
		jvRoot["root"] = m_strAppFolder;
		if (!GetSignFolderInfo(m_strAppFolder, jvRoot, true)) {
			ZLog::ErrorV(">>> Can't get BundleID, BundleVersion, or BundleExecute in Info.plist! %s\n", m_strAppFolder.c_str());
			return false;
		}
		if (!GetObjectsToSign(m_strAppFolder, jvRoot)) {
			return false;
		}
		GetNodeChangedFiles(jvRoot, excludeProvisioning);
	} else {
		jvRoot.read_from_file("./.zsign_cache/%s.json", strCacheName.c_str());
	}

	string strAppName = jvRoot["name"];

#ifdef _WIN32
	iconv ic;
	strAppName = ic.U82A(strAppName);
#endif

	ZLog::PrintV(">>> Signing: \t%s ...\n", m_strAppFolder.c_str());
	ZLog::PrintV(">>> AppName: \t%s\n", strAppName.c_str());
	ZLog::PrintV(">>> BundleId: \t%s\n", jvRoot["bundle_id"].as_cstr());
	ZLog::PrintV(">>> Version: \t%s\n", jvRoot["bundle_version"].as_cstr());
	ZLog::PrintV(">>> TeamId: \t%s\n", m_pSignAsset->m_strTeamId.c_str());
	ZLog::PrintV(">>> SubjectCN: \t%s\n", m_pSignAsset->m_strSubjectCN.c_str());
	ZLog::PrintV(">>> ReadCache: \t%s\n", m_bForceSign ? "NO" : "YES");
	ZLog::PrintV(">>> Exclude MobileProvision: \t%s\n", excludeProvisioning ? "NO" : "YES");

	if (SignNode(jvRoot)) {
		if (bEnableCache) {
			ZFile::CreateFolder("./.zsign_cache");
			jvRoot.style_write_to_file("./.zsign_cache/%s.json", strCacheName.c_str());
		}
		return true;
	}

	return false;
}
