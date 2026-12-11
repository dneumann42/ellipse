import std/[algorithm, times]
import nifkit
import ../serialization/types as serializationTypes

export serializationTypes.SerializationFormat, serializationTypes.SerializedBundle,
  serializationTypes.format, serializationTypes.extension,
  serializationTypes.storeSectionPayload, serializationTypes.hasSectionPayload,
  serializationTypes.sectionPayload, serializationTypes.sectionPayloads,
  serializationTypes.deleteSectionPayload, serializationTypes.storedSectionNames,
  serializationTypes.SchemaDef, serializationTypes.SchemaRegistry,
  serializationTypes.SchemaKey, serializationTypes.Migration,
  serializationTypes.MigrationStep, serializationTypes.schemas,
  serializationTypes.codecLimits, serializationTypes.codecOptions,
  serializationTypes.newSchemaRegistry, serializationTypes.newSerializedBundle

type
  ProfileFormat* = serializationTypes.SerializationFormat
  ProfileData* = serializationTypes.SerializedBundle

  GameProfile* = object
    name*: string
    createdAt*: DateTime
    savedAt*: DateTime
    lastLoadedAt*: DateTime

  GameProfileManager* = object
    applicationId: string
    serializationFormat: ProfileFormat
    codecLimits: CodecLimits
    codecOptions: TypedCodecOptions
    schemas: SchemaRegistry
    gameProfiles: seq[GameProfile]

proc applicationId*(self: GameProfileManager): string {.raises: [].} =
  self.applicationId

proc format*(self: GameProfileManager): ProfileFormat {.raises: [].} =
  self.serializationFormat

proc gameProfiles*(self: GameProfileManager): seq[GameProfile] {.raises: [].} =
  self.gameProfiles

proc codecLimits*(self: GameProfileManager): CodecLimits {.raises: [].} =
  self.codecLimits

proc codecOptions*(self: GameProfileManager): TypedCodecOptions {.raises: [].} =
  self.codecOptions

proc schemas*(self: GameProfileManager): SchemaRegistry {.raises: [].} =
  self.schemas

proc newGameProfileManager*(applicationId: string, format: ProfileFormat,
                            limits: CodecLimits,
                            options: TypedCodecOptions,
                            schemas: SchemaRegistry = nil): GameProfileManager {.raises: [].} =
  GameProfileManager(applicationId: applicationId, serializationFormat: format,
    codecLimits: limits, codecOptions: options,
    schemas: if schemas.isNil: newSchemaRegistry() else: schemas,
    gameProfiles: @[])

proc nowUtc*(): DateTime {.raises: [].} =
  fromUnix(getTime().toUnix).utc

proc sortProfiles*(profiles: var seq[GameProfile]) {.raises: [].} =
  sort(profiles, proc (a, b: GameProfile): int =
    if a.name < b.name: -1
    elif a.name > b.name: 1
    else: 0)

proc replaceCachedProfiles*(self: var GameProfileManager,
                            profiles: seq[GameProfile]) {.raises: [].} =
  self.gameProfiles = profiles

proc syncCache*(self: var GameProfileManager, profile: GameProfile) {.raises: [].} =
  for i in 0 ..< self.gameProfiles.len:
    if self.gameProfiles[i].name == profile.name:
      self.gameProfiles[i] = profile
      return
  self.gameProfiles.add(profile)
  sortProfiles(self.gameProfiles)

proc removeCached*(self: var GameProfileManager, profileName: string) {.raises: [].} =
  for i in countdown(self.gameProfiles.high, 0):
    if self.gameProfiles[i].name == profileName:
      self.gameProfiles.delete(i)
