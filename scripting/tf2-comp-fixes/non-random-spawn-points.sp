#define POINTS_CLUSTER_DISTANCE 300

/* *********************** Types *********************** */

enum struct Point {
    float x;
    float y;

    // mostly ignored, only for teleportation
    float z; 

    float angle[3];
}

enum struct Spawn {
    Point max_pos;
    Point min_pos;

    ArrayList teamspawns;   
}

/* *********************** Variables *********************** */

static ConVar       g_convar;
static bool         g_has_processed_spawns;
static ArrayList    g_spawns;
static ArrayList    g_teamspawns;
static ArrayList    g_teamspawns_taken;
static ArrayList    g_class_priority;

/* *********************** Init *********************** */

void NonRandomSpawnPoints_Setup(Handle game_config) {
    StartPrepSDKCall(SDKCall_Entity);

    /* ??? */
    //PrepSDKCall_SetFromConf(game_config, SDKConf_Virtual, "CTFWeaponBase::SecondaryAttack");
    //if ((g_call_CTFWeaponBase_SecondaryAttack = EndPrepSDKCall()) == INVALID_HANDLE) {
    //    SetFailState("Failed to finalize SDK call to CTFWeaponBase::SecondaryAttack");
    //}

    HookEvent("round_start", NonRandomSpawnPoints_RoundStart, EventHookMode_Post);
    HookEvent("player_spawn", NonRandomSpawnPoints_PlayerSpawn, EventHookMode_Post);

    g_convar = CreateConVar("sm_non_random_spawn_points", "0", _, FCVAR_NOTIFY, true, 0.0, true, 1.0);

    /* DEBUG ONLY */ 
    RegConsoleCmd("sm_debugspawns", Command_DebugSpawns, "Prints all info_player_teamspawn positions");

    RegConsoleCmd("cf_spawn_class_priority", NonRandomSpawnPoints_CmdSetClassPriority, 
                    "Sets the class priority order for fixed spawing points");
}

/* *********************** Point *********************** */

// this ignores the z coordinate as mostly these points are on the same hight anyways
float Point_Distance(Point a, Point b) {
    return SquareRoot( Pow(a.x - b.x, 2.0) + Pow(a.y - b.y, 2.0) );
}

bool Point_Equal(Point lhs, Point rhs) {
    return (lhs.x == rhs.x && lhs.y == rhs.y && lhs.z == rhs.z);
}

// calculates how close to the center of the spawn `vec` is
float Point_DistanceToCenter(Point vec, Spawn spawn) {
    Point mid;
    mid.x = spawn.max_pos.x - spawn.min_pos.x; 
    mid.y = spawn.max_pos.y - spawn.min_pos.y; 

    return Point_Distance(mid, vec);
}

// calculates the distance from vector `vec` inside of `spawn` 
// to the edge facing the general direction given by the spawn.
// thanks benpl
float Point_DistanceToSpawnFace(Point vec, Spawn spawn) {
    float direction[2];
    direction = Spawn_GetDirection(spawn);

    float alpha = direction[0];
    float beta = direction[1];

    float d1 = -1.0;
    float d2 = -1.0;
    float d3 = -1.0;
    float d4 = -1.0;

    float a = vec.x;
    float b = vec.y;
    float y0 = spawn.min_pos.y;
    float y1 = spawn.max_pos.y;
    float x0 = spawn.min_pos.x;
    float x1 = spawn.max_pos.x;

    if(alpha != 0) {
        d1 = (y1 - a) / alpha; 
        d2 = (y0 - a) / alpha;
    }
    if(beta != 0) {
        d3 = (x1 - b) / beta;
        d4 = (x0 - b) / beta;
    }

    float deltas[4];
    deltas[0] = d1;
    deltas[1] = d2;
    deltas[2] = d3;
    deltas[3] = d4;
    float found_delta = d1;

    // finding the smallest deltas while ignoring negatives
    for(int i = 0; i < 4; ++i) {
        if(found_delta < 0  || 
           ( deltas[i] < found_delta && deltas[i] >= 0 ) // negative ones indicate the ray is going 
        ) {                                              // the opposite way of the direction vector
            found_delta = deltas[i];
        }
    }

    // due to the vector direction given by the Spawn, this is already the correct distance away. 
    // it is physically not possible for this not to exist, unless `vec` is not inside of 
    // the box shown by Spawn
    // in that case, tough luck
    return found_delta;
}

// this is sadly neccessary, we just assume that no 2 points overlap
// but if they do, it's desired behaviour to ignore one of them 
int Teamspawn_Indexof(Point teamspawn) {
    if(!g_has_processed_spawns)
        return -1;

    for(int i = 0; i < g_teamspawns.Length; ++i) {
        Point ts;
        g_teamspawns.GetArray(i, ts, sizeof(Point));

        if(Point_Equal(ts, teamspawn)) 
            return i;
    }

    // This should never happen!
    return -1;
}

void Teamspawn_Take(int idx) {
    if(!g_has_processed_spawns || idx < 0)
        return;

    g_teamspawns_taken.Set(idx, true);
}

bool Teamspawn_IsTaken(int idx) {
    if(!g_has_processed_spawns || idx < 0)
        return true;
    
    return g_teamspawns_taken.Get(idx);
}

// being close to the edge of the spawn takes priority over how centered you are.
public int Teamspawn_CompareToSpawn(int lhs, int rhs, Handle harrayRaw, Handle hspawnsRaw) {
    Spawn spawn;
    ArrayList harray = ArrayList:harrayRaw;
    ArrayList hspawns = ArrayList:hspawnsRaw;

    Point a;
    Point b;
    harray.GetArray(lhs, a, sizeof(Point));
    harray.GetArray(rhs, b, sizeof(Point));

    hspawns.GetArray(0, spawn, sizeof(Spawn));

    float da_edge = Point_DistanceToSpawnFace(a, spawn);
    float db_edge = Point_DistanceToSpawnFace(b, spawn);

    if(da_edge < db_edge)
        return -1;
    if(da_edge > db_edge)
        return 1;

    float da_ctr = Point_DistanceToCenter(a, spawn);
    float db_ctr = Point_DistanceToCenter(b, spawn);

    if(da_ctr < db_ctr)
        return -1;
    if(da_ctr > db_ctr)
        return 1;

    return 0;
}


/* *********************** Spawn *********************** */

Spawn Spawn_init(ArrayList teamspawns) {
    Spawn spawn;
    PrintToChat(1, "=== POINT ===");
    ArrayList newTeamspawns = new ArrayList(sizeof(Point));

    for(int i = 0; i < teamspawns.Length; ++i) {
        Point pushme;
        teamspawns.GetArray(i, pushme, sizeof(Point));
        newTeamspawns.PushArray(pushme, sizeof(Point)); 
        PrintToChat(1, "has #%d Point(%f | %f)", newTeamspawns.Length, pushme.x, pushme.y);
    }

    spawn.teamspawns = newTeamspawns;

    if(teamspawns.Length == 0)
        return spawn;

    float maxx = teamspawns.Get(0, Point::x);
    float maxy = teamspawns.Get(0, Point::y);

    float minx = teamspawns.Get(0, Point::x);
    float miny = teamspawns.Get(0, Point::y);

    for(int i = 1; i < teamspawns.Length; ++i) {
        Point current;
        teamspawns.GetArray(i, current, sizeof(Point));
        
        if(current.x > maxx)        maxx = current.x;
        else if(current.x < minx)   minx = current.x;
        
        if(current.y > maxy)        maxy = current.y;
        else if(current.y < miny)   miny = current.y;
    }

    spawn.max_pos.x = maxx;
    spawn.max_pos.y = maxy;

    spawn.min_pos.x = minx; 
    spawn.min_pos.y = miny;

    PrintToChat(1, "has ( max(%f | %f) min(%f | %f) points(%d)",
            spawn.max_pos.x, spawn.max_pos.y,
            spawn.min_pos.x, spawn.min_pos.y,
            spawn.teamspawns.Length);

    return spawn;
}

float[] Spawn_GetDirection(Spawn spawn) {
    // TODO: instead use the most common direction in the points given by `teamspawns`
    float direction[2] = {0.0, 0.0};

    if(spawn.teamspawns.Length == 0)
        return direction;

    for(int i = 0; i < spawn.teamspawns.Length; ++i) {
        Point teamspawn;
        spawn.teamspawns.GetArray(i, teamspawn, sizeof(Point));

        direction[0] += teamspawn.angle[0];
        direction[1] += teamspawn.angle[1];
    }

    direction[0] /= spawn.teamspawns.Length;
    direction[1] /= spawn.teamspawns.Length;
   
    // convert from euler angles to forward vector, ignoring roll
    float cp = Cosine(direction[0]);
    float sp = Sine(direction[0]);
    float cy = Cosine(direction[1]);

    direction[0] = cp * cy;
    direction[1] = sp;
    
    // turn into a unit vector
    float len = SquareRoot(
        Pow(direction[0], 2.0) +
        Pow(direction[1], 2.0)
    );

    if(len == 0)
        return direction;

    direction[0] /= len;
    direction[1] /= len;

    return direction;
}

/* *********************** Global *********************** */

void FillTeamspawnsTaken() {
    if(!g_has_processed_spawns)
        return;

    g_teamspawns_taken = new ArrayList(1 /* sizeof(bool) */);

    for(int i = 0; i < g_teamspawns.Length; ++i) 
        g_teamspawns_taken.Push(false);
}

// using hierarchical clustering, single points get compiled into spawn areas
ArrayList GetAllSpawnsFor(ArrayList teamspawns) {
    ArrayList spawns = new ArrayList(sizeof(Spawn));

    bool[] teamVisited = new bool[teamspawns.Length];
    for(int i = 0; i < teamspawns.Length; ++i)
        teamVisited[i] = false;

    for(int i = 0; i < teamspawns.Length; ++i) {
        if(teamVisited[i])
            continue;

        ArrayList groupPoints = new ArrayList(sizeof(Point));
        
        Point tmp;
        teamspawns.GetArray(i, tmp, sizeof(Point));
        groupPoints.PushArray(tmp, sizeof(Point));
        teamVisited[i] = true;

        for(int j = i + 1; j < teamspawns.Length; ++j) {
            if(teamVisited[j])
                continue;

            bool added = false;
            for(int k = 0; k < groupPoints.Length; ++k) {
                Point a;
                Point b;
                teamspawns.GetArray(j, a, sizeof(Point));
                groupPoints.GetArray(k, b, sizeof(Point));
                
                if(Point_Distance(a, b) <= POINTS_CLUSTER_DISTANCE) {
                    groupPoints.PushArray(a, sizeof(Point));
                    teamVisited[j] = true;
                    added = true;

                    break;
                }
            }

            if(added)
                j = i;
        }

        spawns.PushArray(Spawn_init(groupPoints), sizeof(Spawn));
    }

    return spawns;
}

ArrayList GetAllTeamSpawns() {
    int ent = -1;
    ArrayList teamspawns = new ArrayList(sizeof(Point)); 

    while((ent = FindEntityByClassname(ent, "info_player_teamspawn")) != -1) {
        float vecOrigin[3];
        GetEntPropVector(ent, Prop_Data, "m_vecOrigin", vecOrigin);

        Point vec;
        vec.x = vecOrigin[0];
        vec.y = vecOrigin[1];
        vec.z = vecOrigin[2];
        GetEntPropVector(ent, Prop_Data, "m_angRotation", vec.angle);

        teamspawns.PushArray(vec, sizeof(Point));

        Point dv;
        teamspawns.GetArray(teamspawns.Length-1, dv, sizeof(Point));
        PrintToChat(1, "Found Point (%f | %f)", dv.x, dv.y);
    }

    return teamspawns;
}

Point GetClosestTeamspawnFor(int client, ArrayList teamspawns) {
    float posArr[3];
    GetClientAbsOrigin(client, posArr);

    Point pos;
    pos.x = posArr[0];
    pos.y = posArr[1];
    pos.z = posArr[2];

    for(int i = 0; i < teamspawns.Length; ++i) {
        Point spawn;
        teamspawns.GetArray(i, spawn, sizeof(Point));
        if(Point_Distance(spawn, pos) < POINTS_CLUSTER_DISTANCE)
            return spawn;
    }

    PrintToChat(1, "WARNING, unable to find any close by teamspawns!");
    return pos;
}

Spawn GetSpawnForTeamSpawn(Point teamspawn) {
    for(int i = 0; i < g_spawns.Length; ++i) {
        Spawn spawn;
        g_spawns.GetArray(i, spawn, sizeof(Spawn));

        if(
            spawn.min_pos.x <= teamspawn.x &&
            spawn.min_pos.y <= teamspawn.y &&
            spawn.max_pos.x >= teamspawn.x &&
            spawn.max_pos.y >= teamspawn.y 
        ) {
            // we sadly still have to iterate over every point, 
            // since only using max_pos and min_pos can give false positives
            // we check regardless to increase performance
            for(int j = 0; j < spawn.teamspawns.Length; ++j) {
                Point ts;
                spawn.teamspawns.GetArray(j, ts, sizeof(Point));

                if(Point_Equal(ts, teamspawn)) 
                    return spawn;
            }
        }
    }

    PrintToChat(1, "WARNING, unable to find spawn for teamspawn! Has been clustered already?");
}

Point GetTeamspawnForClient(int client, Spawn spawn) {
    TFClassType class = TF2_GetPlayerClass(client);

    // Pass `spawn` in so CompareSpawnEntries knows what spawn context to use
    ArrayList spawns = new ArrayList(sizeof(Spawn));
    spawns.PushArray(spawn, sizeof(Spawn));

    Handle hspawns = Handle:spawns;
    
    // TODO: we sort here more than once, help
    spawn.teamspawns.SortCustom(Teamspawn_CompareToSpawn, hspawns);

    CloseHandle(hspawns);
    
    for(int i = 0; i < g_class_priority.Length; ++i) {
        if(i >= spawn.teamspawns.Length) {
            // i cannot stress enough how fucked we are if this happens 
            break;
        }

        Point ts;
        spawn.teamspawns.GetArray(i, ts, sizeof(Point));
        int ts_idx = Teamspawn_Indexof(ts);

        if(g_class_priority.Get(i) == class && !Teamspawn_IsTaken(ts_idx)) {
            Teamspawn_Take(ts_idx);
            return ts;
        }
    }
    // TODO: check here whether
}

/* *********************** Public *********************** */

// -> cf_spawn_class_priority <class> <class> <class...> 
// sets the priority order for spawning players at round spawn. 
// classes that spawn but arent in the list get put in last
public Action NonRandomSpawnPoints_CmdSetClassPriority(int client, int args) {
    g_class_priority = new ArrayList(1 /* sizeof(TFClassType) */);

    for(int i = 0; i < args; ++i) {
        char class_name[20];
        GetCmdArg(i, class_name, sizeof(class_name));
        TFClassType class = TF2_GetClass(class_name);

        g_class_priority.Push(class);
    }
}

public Action Command_DebugSpawns(int client, int args) {
    ArrayList teamspawns = new ArrayList(sizeof(Point));
    ArrayList spawns = new ArrayList(sizeof(Spawn));

    teamspawns = GetAllTeamSpawns();
    PrintToChat(1, "Found %d TeamSpawns", teamspawns.Length);
    spawns = GetAllSpawnsFor(teamspawns);

    PrintToChat(1, "Found %d Spawns", spawns.Length);
    for(int i = 0; i < spawns.Length; ++i) {
        Spawn spawn;
        spawns.GetArray(i, spawn, sizeof(Spawn));
        PrintToChat(1,
            "Found Spawn(%f, %f) with # of spawns = %d",
            spawn.max_pos.x, spawn.max_pos.y, spawn.teamspawns.Length
        );
    }

    return Plugin_Handled;
}

/* *********************** Events *********************** */

public Action NonRandomSpawnPoints_PlayerSpawn(Event event, const char[] name, bool dontBroadcast) {
    int userid = event.GetInt("userid");
    int client = GetClientOfUserId(userid);

    if(client <= 0 || !IsClientInGame(client))
        return Plugin_Continue;
  
    Point closestTeamspawn;
    Point actualSpawn;
    Spawn currentSpawn;

    if(!g_has_processed_spawns) {
        g_teamspawns            = GetAllTeamSpawns();
        g_spawns                = GetAllSpawnsFor(g_teamspawns);
        g_has_processed_spawns  = true;

        FillTeamspawnsTaken();
    }

    closestTeamspawn        = GetClosestTeamspawnFor(client, g_teamspawns);
    currentSpawn            = GetSpawnForTeamSpawn(closestTeamspawn);
    actualSpawn             = GetTeamspawnForClient(client, currentSpawn);

    float rawSpawn[3];
    rawSpawn[0] = actualSpawn.x;
    rawSpawn[1] = actualSpawn.y;
    rawSpawn[2] = actualSpawn.z;

    TeleportEntity(client, rawSpawn, NULL_VECTOR, NULL_VECTOR);

    return Plugin_Continue;
}

public Action NonRandomSpawnPoints_RoundStart(Event event, const char[] name, bool dontBroadcast) {
    int ent = -1;
    while((ent = FindEntityByClassname(ent, "info_player_teamspawn")) != -1)
    {
        float vecOrigin[3];
        GetEntPropVector(ent, Prop_Data, "m_vecOrigin", vecOrigin);

        PrintToServer("Spawn entity %d at (%.1f, %.1f, %.1f)", ent, vecOrigin[0], vecOrigin[1], vecOrigin[2]);
    }
    return Plugin_Continue;
}
